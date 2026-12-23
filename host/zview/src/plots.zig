const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const source = @import("source.zig");
const rerun_mod = @import("rerun.zig");
const csv = @import("csv.zig");

const nan = std.math.nan(f32);
const isNan = std.math.isNan;

pub const Fixed = enum { offset, heading, confidence, loop, detect };
pub const Kind = enum { fixed, channel, csv, pc };
pub const Pc = enum { offset, diff };
pub const max_series = 5 + 1 + c.RUNLOG_MAX_CHANNELS + 256;

pub const Series = struct {
    name: [csv.name_len]u8 = @splat(0),
    color: ui.Color,
    kind: Kind,
    index: usize,

    pub fn nameStr(s: *const Series) []const u8 {
        return std.mem.sliceTo(&s.name, 0);
    }
};

fn mk(name: []const u8, color: ui.Color, kind: Kind, index: usize) Series {
    var s: Series = .{ .color = color, .kind = kind, .index = index };
    source.copyName(&s.name, name);
    return s;
}

pub fn makeSeries(src: *const source.Source, out: []Series) usize {
    const fixed_names = [_][]const u8{ "offset px", "heading deg", "confidence", "loop ms", "detect us" };
    const fixed_col = [_]ui.Color{ ui.orange, ui.amber, ui.muted, ui.red, ui.muted };
    const col = [_]ui.Color{ ui.teal, ui.green, ui.blue, ui.amber_light, ui.cyan, ui.algo_colors[4], ui.algo_colors[5] };
    var n: usize = 0;
    var ci: usize = 0;
    if (src.kind != .csv) {
        for (fixed_names, 0..) |name, k| {
            out[n] = mk(name, fixed_col[k], .fixed, k);
            n += 1;
            if (k == @backingInt(Fixed.offset) and src.kind != .live) {
                out[n] = mk("pc - robot px", ui.teal, .pc, @backingInt(Pc.diff));
                n += 1;
            }
        }
        for (0..src.hdr.channel_count) |ch| {
            out[n] = mk(source.cstr(&src.hdr.channel[ch]), col[ci % col.len], .channel, ch);
            ci += 1;
            n += 1;
        }
    }
    for (0..src.csv.cols) |cl| {
        if (n >= out.len) break;
        if (src.csv.key_col == cl) continue;
        var numeric = false;
        for (0..src.csv.rows) |r| {
            if (isNan(src.csv.get(r, cl)) == false) {
                numeric = true;
                break;
            }
        }
        if (numeric == false) continue;
        out[n] = mk(src.csv.name(cl), col[ci % col.len], .csv, cl);
        ci += 1;
        n += 1;
    }
    return n;
}

pub fn seriesValue(src: *const source.Source, rr: *const rerun_mod.Rerun, i: usize, se: *const Series) f32 {
    switch (se.kind) {
        .csv => return src.csvValue(i, se.index),
        .pc => {
            if (se.index == @backingInt(Pc.diff)) return rr.diff(src, i);
            return if (rr.algo != null and i < rr.n) rr.off[i] else nan;
        },
        .channel => return src.recAt(i).channel[se.index],
        .fixed => {
            const r = src.recAt(i);
            const f = source.found(r);
            return switch (@as(Fixed, @fromBackingInt(@intCast(se.index)))) {
                .offset => if (f) r.offset_px else nan,
                .heading => if (f) r.heading_deg else nan,
                .confidence => if (f) r.confidence else 0,
                .loop => if (r.loop_us != 0) @as(f32, @floatFromInt(r.loop_us)) / 1000.0 else nan,
                .detect => if (r.detect_us != 0) @as(f32, @floatFromInt(r.detect_us)) else nan,
            };
        },
    }
}

pub const Samples = struct {
    src: *const source.Source,
    rr: *const rerun_mod.Rerun,
    se: *const Series,
    rows: bool,
    shift: f32 = 0,

    pub fn of(src: *const source.Source, rr: *const rerun_mod.Rerun, se: *const Series) Samples {
        return .{ .src = src, .rr = rr, .se = se, .rows = se.kind == .csv and src.csv_timed };
    }

    fn count(s: *const Samples) usize {
        return if (s.rows) s.src.csv.rows else s.src.count();
    }

    fn t(s: *const Samples, i: usize) f32 {
        return (if (s.rows) s.src.csv_t_ms[i] else s.src.tMs(i)) + s.shift;
    }

    fn v(s: *const Samples, i: usize) f32 {
        return if (s.rows) s.src.csv.get(i, s.se.index) else seriesValue(s.src, s.rr, i, s.se);
    }

    fn first(s: *const Samples, t0: f32) usize {
        const tt = t0 - s.shift;
        if (s.rows == false) return s.src.indexAt(tt);
        return s.src.csvRowAt(tt) orelse 0;
    }
};

pub fn valueAt(src: *const source.Source, rr: *const rerun_mod.Rerun, se: *const Series, idx: usize) f32 {
    const s = Samples.of(src, rr, se);
    if (s.rows == false) return seriesValue(src, rr, idx, se);
    return src.csv.get(src.csvRowAt(src.tMs(idx)), se.index);
}

fn plotRange(sm: *const Samples, v0: f32, v1: f32, lo: *f32, hi: *f32) void {
    const n = sm.count();
    var i = sm.first(v0);
    while (i < n) : (i += 1) {
        const t = sm.t(i);
        if (isNan(t)) continue;
        if (t > v1) break;
        const v = sm.v(i);
        if (isNan(v)) continue;
        lo.* = @min(lo.*, v);
        hi.* = @max(hi.*, v);
    }
}

fn plotLine(sm: *const Samples, color: ui.Color, area: ui.Rect, v0: f32, v1: f32, lo: f32, hi: f32) void {
    const span = hi - lo;
    const n = sm.count();
    const cols: usize = @intFromFloat(@max(area.width, 0));
    var have_prev = false;
    var prev_x: f32 = 0;
    var prev_y: f32 = 0;
    var i = sm.first(v0);
    const fcols: f32 = @floatFromInt(@max(cols, 1));
    for (0..cols) |col| {
        const fc: f32 = @floatFromInt(col);
        const ta = v0 + (v1 - v0) * fc / fcols;
        const tb = v0 + (v1 - v0) * (fc + 1) / fcols;
        var clo = std.math.inf(f32);
        var chi = -std.math.inf(f32);
        var cfirst = nan;
        var clast = nan;
        while (i < n) {
            const t = sm.t(i);
            if (isNan(t) == false and t >= tb) break;
            const v = sm.v(i);
            if (isNan(t) == false and t >= ta and isNan(v) == false) {
                if (isNan(cfirst)) cfirst = v;
                clast = v;
                clo = @min(clo, v);
                chi = @max(chi, v);
            }
            i += 1;
        }
        if (isNan(cfirst)) continue;
        const x = area.x + fc;
        const yf = area.y + area.height * (hi - cfirst) / span;
        if (have_prev) ui.line(prev_x, prev_y, x, yf, 1, color);
        const ytop = area.y + area.height * (hi - chi) / span;
        const ybot = area.y + area.height * (hi - clo) / span;
        ui.fillXywh(x, @floor(ytop), 1, @max(1, @floor(ybot) - @floor(ytop) + 1), color);
        prev_x = x;
        prev_y = area.y + area.height * (hi - clast) / span;
        have_prev = true;
    }
}

pub const Layer = struct {
    s: Samples,
    color: ui.Color,
};

pub fn drawPlot(ly: []const Layer, area: ui.Rect, v0: f32, v1: f32, out_lo: *f32, out_hi: *f32) void {
    ui.fillRect(area, ui.surface_low);
    var lo = std.math.inf(f32);
    var hi = -std.math.inf(f32);
    for (ly) |*l| plotRange(&l.s, v0, v1, &lo, &hi);
    if (lo > hi) {
        lo = 0;
        hi = 1;
    }
    if (hi - lo < 1e-6) {
        lo -= 0.5;
        hi += 0.5;
    }
    const m = 0.08 * (hi - lo);
    lo -= m;
    hi += m;
    out_lo.* = lo;
    out_hi.* = hi;
    if (lo < 0 and hi > 0) {
        const zy = area.y + area.height * (hi / (hi - lo));
        ui.hline(area.x, area.x + area.width - 1, zy, ui.line_soft);
    }
    var k = ly.len;
    while (k > 0) {
        k -= 1;
        plotLine(&ly[k].s, ly[k].color, area, v0, v1, lo, hi);
    }
}

pub fn sharpness(y: []const u8, w: usize, h: usize) f32 {
    var sum: u64 = 0;
    for (0..h) |row| {
        const p = y[row * w ..][0..w];
        for (0..w - 1) |x| {
            const d = @as(i32, p[x + 1]) - p[x];
            sum += @intCast(d * d);
        }
    }
    return @floatFromInt(sum);
}

pub const Histo = struct {
    bin: [256]u32 = @splat(0),
    total: u32 = 0,
    peak: u32 = 0,
    min: i32 = 0,
    max: i32 = 0,
    otsu: i32 = 0,
    mean: f32 = 0,
    sat: f32 = 0,

    pub fn make(hs: *Histo, px: []const u8) void {
        hs.* = .{};
        for (px) |p| hs.bin[p] += 1;
        hs.total = @intCast(px.len);
        if (px.len == 0) return;
        var sum: f64 = 0;
        hs.min = 255;
        for (0..256) |v| {
            if (hs.bin[v] == 0) continue;
            if (v < hs.min) hs.min = @intCast(v);
            hs.max = @intCast(v);
            if (hs.bin[v] > hs.peak) hs.peak = hs.bin[v];
            sum += @as(f64, @floatFromInt(v)) * @as(f64, @floatFromInt(hs.bin[v]));
        }
        const n: f64 = @floatFromInt(px.len);
        hs.mean = @floatCast(sum / n);
        hs.sat = @as(f32, @floatFromInt(hs.bin[0] + hs.bin[255])) / @as(f32, @floatCast(n));
        var w0: f64 = 0;
        var sum0: f64 = 0;
        var best: f64 = -1;
        for (1..256) |t| {
            const b: f64 = @floatFromInt(hs.bin[t - 1]);
            w0 += b;
            sum0 += @as(f64, @floatFromInt(t - 1)) * b;
            const w1 = n - w0;
            if (w0 == 0 or w1 == 0) continue;
            const m0 = sum0 / w0;
            const m1 = (sum - sum0) / w1;
            const vr = w0 * w1 * (m0 - m1) * (m0 - m1);
            if (vr > best) {
                best = vr;
                hs.otsu = @intCast(t);
            }
        }
    }

    pub fn draw(hs: *const Histo, area: ui.Rect, threshold: ?i32) void {
        ui.fillRect(area, ui.surface_low);
        if (hs.total == 0) return;
        const top = @sqrt(@as(f32, @floatFromInt(hs.peak)));
        const bw = area.width / 256.0;
        for (0..256) |v| {
            if (hs.bin[v] == 0) continue;
            const bh = @max(1.0, area.height * @sqrt(@as(f32, @floatFromInt(hs.bin[v]))) / top);
            ui.fillXywh(area.x + bw * @as(f32, @floatFromInt(v)), area.y + area.height - bh, @max(1.0, bw), bh, ui.muted);
        }
        if (threshold) |t| ui.fillXywh(area.x + bw * @as(f32, @floatFromInt(t)) - 1, area.y, 2, area.height, ui.amber);
        ui.fillXywh(area.x + bw * @as(f32, @floatFromInt(hs.otsu)) - 1, area.y, 2, area.height, ui.cyan);
    }
};
