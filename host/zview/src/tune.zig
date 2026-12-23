const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const input = @import("input.zig");
const fmt = @import("fmt.zig");
const rl = @import("raylib");
const log = std.log.scoped(.tune);

pub const max_algos = 16;
const max_rows = 64;
const params_dir = "params";
const knob_name_chars = 19;
const knob_value_chars = 6;

pub fn knob(i: usize) *const c.line_knob_t {
    return @ptrCast(&c.line_knobs[i]);
}

pub fn knobCount() usize {
    return @intCast(c.line_knob_count);
}

pub fn algoName(a: usize) []const u8 {
    return std.mem.span(c.line_algos[a].name);
}

pub fn usedBy(k: usize, algo: usize) bool {
    return c.line_knob_used_by(knob(k), c.line_algos[algo].name);
}

pub fn knobName(k: usize) []const u8 {
    return std.mem.span(knob(k).name);
}

fn loadParams(gpa: std.mem.Allocator, io: std.Io, path: []const u8, p: *c.line_params_t) usize {
    const data = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20)) catch return 0;
    defer gpa.free(data);
    var it = std.mem.tokenizeAny(u8, data, " \t\r\n");
    var loaded: usize = 0;
    while (it.next()) |name| {
        const val = it.next() orelse break;
        const v = std.fmt.parseFloat(f32, val) catch break;
        for (0..knobCount()) |i| {
            if (std.mem.eql(u8, name, knobName(i))) {
                c.line_knob_set(p, knob(i), v);
                loaded += 1;
            }
        }
    }
    return loaded;
}

pub fn ensureDir(io: std.Io, dir: []const u8) !void {
    std.Io.Dir.cwd().createDir(io, dir, .default_dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
}

pub const Hit = struct {
    knob: usize,
    row: ui.Rect,
    track: ui.Rect,
};

pub const Tune = struct {
    n_algos: usize = 0,
    params: [max_algos]c.line_params_t = undefined,
    algo: ?usize = null,
    vis: [max_rows]usize = undefined,
    n_vis: usize = 0,
    sel: usize = 0,
    knob_sel: usize = 0,
    hit: [max_rows]Hit = undefined,
    n_hit: usize = 0,
    drag_knob: ?usize = null,
    drag_x: f32 = 0,
    drag_w: f32 = 1,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) Tune {
        var t: Tune = .{};
        t.n_algos = @min(@as(usize, @intCast(c.line_algo_count)), max_algos);
        for (0..t.n_algos) |a| {
            t.params[a] = c.line_params_default;
            _ = loadParams(gpa, io, "params.txt", &t.params[a]);
            var buf: [96]u8 = undefined;
            const path = fmt.str(&buf, "{s}/{s}.txt", .{ params_dir, algoName(a) });
            const n = loadParams(gpa, io, path, &t.params[a]);
            if (n > 0) log.info("loaded {d} knobs from {s}", .{ n, path });
        }
        return t;
    }

    pub fn paramsOf(t: *Tune, a: usize) *c.line_params_t {
        return &t.params[a];
    }

    pub fn save(t: *const Tune, io: std.Io) !void {
        const a = t.algo orelse return error.NoAlgorithm;
        const p = &t.params[a];
        const name = algoName(a);
        try ensureDir(io, params_dir);
        var pbuf: [96]u8 = undefined;
        const path = fmt.str(&pbuf, "{s}/{s}.txt", .{ params_dir, name });
        var out: [4096]u8 = undefined;
        var w: std.Io.Writer = .fixed(&out);
        for (0..knobCount()) |i| {
            if (usedBy(i, a)) try w.print("{s} {d}\n", .{ knobName(i), c.line_knob_get(p, knob(i)) });
        }
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = w.buffered() });
        log.info("saved {s}", .{path});

        var sbuf: [1024]u8 = undefined;
        var so = std.Io.File.stdout().writer(io, &sbuf);
        const o = &so.interface;
        try o.print("const line_params_t line_params_{s} = {{\n", .{name});
        for (0..knobCount()) |i| {
            const k = knob(i);
            const v = c.line_knob_get(p, k);
            var nb: [32]u8 = undefined;
            const field = fmt.str(&nb, ".{s}", .{knobName(i)});
            if (k.type == c.LINE_KNOB_INT) {
                try o.print("    {s:<21} = {d},\n", .{ field, @as(i32, @intFromFloat(v)) });
            } else {
                try o.print("    {s:<21} = {d:.4}f,\n", .{ field, v });
            }
        }
        try o.writeAll("};\n");
        try o.flush();
    }

    pub fn select(t: *Tune, algo: ?usize) void {
        if (algo != t.algo) t.drag_knob = null;
        t.algo = algo;
        t.n_vis = 0;
        const a = algo orelse return;
        for (0..knobCount()) |i| {
            if (t.n_vis < max_rows and usedBy(i, a)) {
                t.vis[t.n_vis] = i;
                t.n_vis += 1;
            }
        }
        t.sel = 0;
        for (0..t.n_vis) |i| {
            if (t.vis[i] == t.knob_sel) t.sel = i;
        }
        if (t.n_vis > 0) t.knob_sel = t.vis[t.sel];
    }

    fn selectKnob(t: *Tune, k: usize) void {
        t.knob_sel = k;
        for (0..t.n_vis) |i| {
            if (t.vis[i] == k) t.sel = i;
        }
    }

    fn hitAt(t: *const Tune, x: f32, y: f32) ?Hit {
        for (t.hit[0..t.n_hit]) |h| {
            if (ui.inRect(h.row, x, y)) return h;
        }
        return null;
    }

    pub fn event(t: *Tune, e: input.Event, keys: bool) bool {
        if (e == .up and e.up.button == .left) t.drag_knob = null;
        const a = t.algo orelse return false;
        if (t.n_vis == 0) return false;
        const p = &t.params[a];
        switch (e) {
            .down => |b| {
                const h = t.hitAt(b.x, b.y) orelse return false;
                const k = knob(h.knob);
                t.selectKnob(h.knob);
                if (b.button == .right) {
                    resetKnob(p, k);
                    return true;
                }
                if (b.button == .left and ui.inRect(h.track, b.x, b.y)) {
                    t.drag_knob = h.knob;
                    t.drag_x = h.track.x + 8;
                    t.drag_w = h.track.width - 16;
                    c.line_knob_set(p, k, valueAt(k, t.drag_x, t.drag_w, b.x));
                    return true;
                }
                return false;
            },
            .motion => |m| {
                const dk = t.drag_knob orelse return false;
                c.line_knob_set(p, knob(dk), valueAt(knob(dk), t.drag_x, t.drag_w, m.x));
                return true;
            },
            .wheel => |w| {
                const m = ui.mouse();
                const h = t.hitAt(m.x, m.y) orelse return false;
                const mult: f32 = if (input.shiftDown()) 10 else 1;
                t.selectKnob(h.knob);
                stepKnob(p, knob(h.knob), (if (w > 0) @as(f32, 1) else -1) * mult);
                return true;
            },
            .char => |ch| {
                if (keys == false) return false;
                const s = input.charStep(ch);
                switch (s.step) {
                    .none => return false,
                    .minus => stepKnob(p, knob(t.knob_sel), -s.mult),
                    .plus => stepKnob(p, knob(t.knob_sel), s.mult),
                }
                return true;
            },
            .key => |k| {
                if (keys == false) return false;
                if (k.key == rl.KEY_UP) {
                    t.sel = (t.sel + t.n_vis - 1) % t.n_vis;
                    t.knob_sel = t.vis[t.sel];
                    return true;
                }
                if (k.key == rl.KEY_DOWN) {
                    t.sel = (t.sel + 1) % t.n_vis;
                    t.knob_sel = t.vis[t.sel];
                    return true;
                }
                if (k.key == rl.KEY_BACKSPACE) {
                    resetKnob(p, knob(t.knob_sel));
                    return true;
                }
                if (k.key == rl.KEY_X) {
                    p.* = c.line_params_default;
                    return true;
                }
                return false;
            },
            else => return false,
        }
    }

    pub fn draw(t: *Tune, x: f32, x_right: f32, y: f32, max_rows_shown: i32) void {
        t.n_hit = 0;
        const a = t.algo orelse return;
        if (max_rows_shown < 1) return;
        const p = &t.params[a];
        const maxr: usize = @intCast(max_rows_shown);
        const more = t.n_vis > maxr;
        const rows = if (more) maxr - 1 else t.n_vis;
        var first: usize = 0;
        if (t.sel >= rows) first = t.sel - rows + 1;

        const track_x = x + ui.char_w * knob_name_chars + 10;
        const track_r = x_right - ui.char_w * knob_value_chars - 12;
        var val: [32]u8 = undefined;
        for (0..rows) |i| {
            if (t.n_hit >= max_rows) break;
            const vi = first + i;
            const ki = t.vis[vi];
            const k = knob(ki);
            const v = c.line_knob_get(p, k);
            const dv = c.line_knob_get(&c.line_params_default, k);
            const changed = @abs(v - dv) > 0.5 * k.step;
            const ry = y + ui.line_h * @as(f32, @floatFromInt(i));
            const row = ui.rect(x - 6, ry - 3, x_right - x + 12, ui.line_h);
            if (vi == t.sel) {
                ui.fillRect(row, ui.hover);
                ui.fillXywh(row.x, row.y, 3, row.height, ui.amber);
            }
            const col = if (changed) ui.amber else ui.text_col;
            ui.text(x, ry, col, knobName(ki));
            ui.textRight(x_right, ry, col, formatKnob(&val, k, v));
            const track = ui.rect(track_x, row.y, track_r - track_x, row.height);
            drawSlider(track, k, v, dv, changed, t.drag_knob == ki);
            t.hit[t.n_hit] = .{ .knob = ki, .row = row, .track = ui.rect(track.x - 8, track.y, track.width + 16, track.height) };
            t.n_hit += 1;
        }
        if (more) {
            var buf: [48]u8 = undefined;
            ui.text(x, y + ui.line_h * @as(f32, @floatFromInt(rows)), ui.faint, fmt.str(&buf, "{d}-{d} of {d}", .{ first + 1, first + rows, t.n_vis }));
        }
    }
};

fn valueAt(k: *const c.line_knob_t, track_x: f32, track_w: f32, mx: f32) f32 {
    const f = std.math.clamp((mx - track_x) / track_w, 0, 1);
    const v = k.min + f * (k.max - k.min);
    return k.min + @round((v - k.min) / k.step) * k.step;
}

fn stepKnob(p: *c.line_params_t, k: *const c.line_knob_t, steps: f32) void {
    c.line_knob_set(p, k, c.line_knob_get(p, k) + steps * k.step);
}

fn resetKnob(p: *c.line_params_t, k: *const c.line_knob_t) void {
    c.line_knob_set(p, k, c.line_knob_get(&c.line_params_default, k));
}

fn formatKnob(buf: []u8, k: *const c.line_knob_t, v: f32) []const u8 {
    if (std.mem.eql(u8, std.mem.span(k.name), "polarity")) {
        const pol: i32 = @intFromFloat(v);
        return if (pol == c.LINE_POL_DARK) "dark" else if (pol == c.LINE_POL_LIGHT) "light" else "auto";
    }
    if (k.type == c.LINE_KNOB_INT) return fmt.str(buf, "{d}", .{@as(i32, @intFromFloat(v))});
    if (k.step >= 1) return fmt.str(buf, "{d:.0}", .{v});
    if (k.step >= 0.1) return fmt.str(buf, "{d:.1}", .{v});
    if (k.step >= 0.01) return fmt.str(buf, "{d:.2}", .{v});
    return fmt.str(buf, "{d:.3}", .{v});
}

fn knobFrac(k: *const c.line_knob_t, v: f32) f32 {
    if (k.max <= k.min) return 0;
    return std.math.clamp((v - k.min) / (k.max - k.min), 0, 1);
}

fn drawSlider(t: ui.Rect, k: *const c.line_knob_t, v: f32, dv: f32, changed: bool, active: bool) void {
    const cy = t.y + t.height / 2;
    const hx = t.x + t.width * knobFrac(k, v);
    const dx = t.x + t.width * knobFrac(k, dv);
    ui.fillXywh(t.x, cy - 2, t.width, 4, ui.line_col);
    ui.fillXywh(t.x, cy - 2, hx - t.x, 4, if (changed) ui.amber else ui.teal);
    ui.fillXywh(dx - 1, cy - 6, 2, 12, ui.muted);
    ui.fillXywh(hx - 3, cy - 7, 6, 14, if (active) ui.amber_light else ui.text_col);
}

pub const AlgoMenu = struct {
    n_algos: usize,
    extra: ?[]const u8 = null,
    open: bool = false,
    hover: usize = 0,
    box: ui.Rect = std.mem.zeroes(ui.Rect),
    item: [max_algos + 1]ui.Rect = undefined,

    pub fn entries(m: *const AlgoMenu) usize {
        return m.n_algos + @intFromBool(m.extra != null);
    }

    fn entryName(m: *const AlgoMenu, i: usize) []const u8 {
        return if (i < m.n_algos) algoName(i) else m.extra.?;
    }

    pub fn event(m: *AlgoMenu, e: input.Event, sel: *usize) bool {
        const n = m.entries();
        if (m.open) {
            switch (e) {
                .motion => |mo| {
                    for (0..n) |i| {
                        if (ui.inRect(m.item[i], mo.x, mo.y)) m.hover = i;
                    }
                    return true;
                },
                .down => |b| {
                    for (0..n) |i| {
                        if (ui.inRect(m.item[i], b.x, b.y)) sel.* = i;
                    }
                    m.open = false;
                    return true;
                },
                .wheel => return true,
                .key => |k| {
                    if (k.key == rl.KEY_UP) {
                        m.hover = (m.hover + n - 1) % n;
                        return true;
                    }
                    if (k.key == rl.KEY_DOWN) {
                        m.hover = (m.hover + 1) % n;
                        return true;
                    }
                    if (k.key == rl.KEY_ENTER or k.key == rl.KEY_KP_ENTER) {
                        sel.* = m.hover;
                        m.open = false;
                        return true;
                    }
                    if (k.key == rl.KEY_ESCAPE) {
                        m.open = false;
                        return true;
                    }
                    return false;
                },
                else => return false,
            }
        }
        switch (e) {
            .down => |b| {
                if (b.button == .left and ui.inRect(m.box, b.x, b.y)) {
                    m.open = true;
                    m.hover = sel.*;
                    return true;
                }
            },
            .wheel => |w| {
                const mo = ui.mouse();
                if (ui.inRect(m.box, mo.x, mo.y)) {
                    sel.* = (sel.* + (if (w < 0) @as(usize, 1) else n - 1)) % n;
                    return true;
                }
            },
            else => {},
        }
        return false;
    }

    pub fn drawBox(m: *AlgoMenu, x: f32, x_right: f32, y: f32, sel: usize, name_color: ui.Color) f32 {
        m.box = ui.rect(x - 6, y - 4, x_right - x + 12, ui.line_h + 6);
        ui.fillRect(m.box, if (m.open) ui.hover else ui.raised);
        ui.frame(m.box, if (m.open) ui.amber else ui.line_col);
        if (sel < m.n_algos) {
            var buf: [32]u8 = undefined;
            ui.text(x, y, name_color, algoName(sel));
            ui.textRight(x_right - 22, y, ui.muted, fmt.str(&buf, "{d} / {d}", .{ sel + 1, m.n_algos }));
        } else {
            ui.text(x, y, ui.text_col, m.entryName(sel));
        }
        ui.arrowDown(x_right - 6, y + ui.line_h / 2 - 2, 10, ui.text_col);
        return y + ui.line_h + 8;
    }

    pub fn drawList(m: *AlgoMenu, x: f32, x_right: f32, sel: usize) void {
        if (m.open == false) return;
        const n = m.entries();
        const ih = ui.line_h + 4;
        const list = ui.rect(m.box.x, m.box.y + m.box.height, m.box.width, ih * @as(f32, @floatFromInt(n)) + 4);
        ui.fillRect(list, ui.surface_low);
        ui.frame(list, ui.line_col);
        var buf: [16]u8 = undefined;
        for (0..n) |i| {
            m.item[i] = ui.rect(list.x + 1, list.y + 2 + ih * @as(f32, @floatFromInt(i)), list.width - 2, ih);
            if (i == m.hover) ui.fillRect(m.item[i], ui.hover);
            const ty = m.item[i].y + 3;
            if (i < m.n_algos) {
                ui.text(x, ty, ui.algoColor(i), m.entryName(i));
                ui.textRight(x_right - 22, ty, ui.faint, fmt.str(&buf, "{d}", .{i + 1}));
            } else {
                ui.text(x, ty, ui.text_col, m.entryName(i));
            }
            if (i == sel) ui.textRight(x_right, ty, ui.amber, "*");
        }
    }
};
