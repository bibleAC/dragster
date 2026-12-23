const std = @import("std");
const c = @import("c");
const csv = @import("csv.zig");

pub const Header = c.runlog_header_t;
pub const Record = c.runlog_record_t;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.source);

pub const header_bytes = c.RUNLOG_HEADER_BYTES;
pub const f_pixels: u32 = c.RUNLOG_F_PIXELS;
pub const f_found: u32 = c.RUNLOG_F_FOUND;

pub fn found(r: *const Record) bool {
    return r.flags & f_found != 0;
}

pub fn cstr(buf: []const u8) []const u8 {
    return std.mem.sliceTo(buf, 0);
}

pub const Kind = enum { log, live, csv };

pub const SaveOptions = struct {
    algo: ?[]const u8 = null,
    params: ?*const c.line_params_t = null,
    note: ?[]const u8 = null,
};

pub const Source = struct {
    kind: Kind = .log,
    path: []const u8 = "",
    hdr: Header = std.mem.zeroes(Header),

    file: ?Io.File = null,
    scratch: []u8 = &.{},
    scratch_of: ?usize = null,

    rec: []Record = &.{},
    t_ms: []f32 = &.{},
    ring_px: []u8 = &.{},
    cap: usize = 0,
    head: usize = 0,
    n: usize = 0,
    t0_us: u32 = 0,
    next_seq: u32 = 0,

    csv: csv.Csv = .{},
    csv_path: []const u8 = &.{},
    csv_row: []?usize = &.{},
    csv_t_ms: []f32 = &.{},
    csv_timed: bool = false,
    time_is_rows: bool = false,

    pub fn deinit(s: *Source, gpa: Allocator, io: Io) void {
        s.csv.deinit(gpa);
        gpa.free(s.csv_path);
        gpa.free(s.csv_row);
        gpa.free(s.csv_t_ms);
        if (s.file) |f| f.close(io);
        gpa.free(s.rec);
        gpa.free(s.t_ms);
        gpa.free(s.ring_px);
        gpa.free(s.scratch);
        s.* = .{};
    }

    fn slot(s: *const Source, i: usize) usize {
        return if (s.kind == .live) (s.head + i) % s.cap else i;
    }

    pub fn count(s: *const Source) usize {
        return s.n;
    }

    pub fn recAt(s: *const Source, i: usize) *const Record {
        return &s.rec[s.slot(i)];
    }

    pub fn tMs(s: *const Source, i: usize) f32 {
        return s.t_ms[s.slot(i)];
    }

    pub fn seq(s: *const Source, i: usize) u32 {
        return s.recAt(i).seq;
    }

    pub fn findSeq(s: *const Source, sq: u32) usize {
        if (s.n == 0) return 0;
        const first = s.seq(0);
        if (sq < first) return 0;
        const i = sq - first;
        return if (i >= s.n) s.n - 1 else i;
    }

    pub fn indexAt(s: *const Source, t: f32) usize {
        if (s.n == 0) return 0;
        var lo: usize = 0;
        var hi: usize = s.n - 1;
        if (t <= s.tMs(0)) return 0;
        if (t >= s.tMs(hi)) return hi;
        while (lo < hi) {
            const mid = (lo + hi + 1) / 2;
            if (s.tMs(mid) <= t) lo = mid else hi = mid - 1;
        }
        return lo;
    }

    pub fn pixels(s: *Source, io: Io, i: usize) ?[]const u8 {
        const pb = s.hdr.pixel_bytes;
        if (i >= s.n or pb == 0) return null;
        const sl = s.slot(i);
        if (s.rec[sl].flags & f_pixels == 0) return null;
        if (s.kind == .live) return s.ring_px[sl * pb ..][0..pb];
        if (s.scratch_of != i) {
            const at = c.runlog_record_offset(&s.hdr, @intCast(i)) + s.hdr.telemetry_bytes;
            const got = s.file.?.readPositionalAll(io, s.scratch[0..pb], at) catch 0;
            if (got != pb) {
                s.scratch_of = null;
                return null;
            }
            s.scratch_of = i;
        }
        return s.scratch[0..pb];
    }

    pub fn readPixels(s: *Source, io: Io, i: usize, buf: []u8) ?[]const u8 {
        const pb = s.hdr.pixel_bytes;
        if (i >= s.n or pb == 0) return null;
        const sl = s.slot(i);
        if (s.rec[sl].flags & f_pixels == 0) return null;
        const out = buf[0..pb];
        if (s.kind == .live) {
            @memcpy(out, s.ring_px[sl * pb ..][0..pb]);
        } else if (s.scratch_of == i) {
            @memcpy(out, s.scratch[0..pb]);
        } else {
            const at = c.runlog_record_offset(&s.hdr, @intCast(i)) + s.hdr.telemetry_bytes;
            const got = s.file.?.readPositionalAll(io, out, at) catch return null;
            if (got != pb) return null;
        }
        return out;
    }

    pub fn dropped(s: *const Source) u32 {
        if (s.n == 0) return 0;
        return s.recAt(s.n - 1).dropped -% s.recAt(0).dropped;
    }

    pub fn csvValue(s: *const Source, i: usize, col: usize) f32 {
        if (s.csv_row.len == 0 or i >= s.n) return std.math.nan(f32);
        return s.csv.get(s.csv_row[i], col);
    }

    pub fn csvRowAt(s: *const Source, t: f32) ?usize {
        if (s.csv_timed == false or s.csv.rows == 0 or t < s.csv_t_ms[0]) return null;
        var lo: usize = 0;
        var hi: usize = s.csv.rows - 1;
        while (lo < hi) {
            const mid = (lo + hi + 1) / 2;
            if (s.csv_t_ms[mid] <= t) lo = mid else hi = mid - 1;
        }
        return lo;
    }

    pub fn attachCsv(s: *Source, gpa: Allocator, io: Io, path: []const u8) !void {
        var cv = try csv.load(gpa, io, path);
        errdefer cv.deinit(gpa);
        const owned = try gpa.dupe(u8, path);
        errdefer gpa.free(owned);
        const row_of = try gpa.alloc(?usize, @max(s.n, 1));
        errdefer gpa.free(row_of);
        var matched: usize = 0;
        var j: usize = 0;
        for (0..s.n) |i| {
            const r = &s.rec[i];
            var row: ?usize = null;
            switch (cv.key_kind) {
                .seq => {
                    if (i < cv.rows and cv.key[i] == @as(f64, @floatFromInt(r.seq))) {
                        row = i;
                    } else for (0..cv.rows) |k| {
                        if (cv.key[k] == @as(f64, @floatFromInt(r.seq))) {
                            row = k;
                            break;
                        }
                    }
                },
                .us => row = nearestRow(&cv, &j, @floatFromInt(r.t_us), 50000.0),
                .ms => row = nearestRow(&cv, &j, @as(f64, @floatFromInt(r.t_us)) / 1000.0, 50.0),
                .none => row = if (i < cv.rows) i else null,
            }
            row_of[i] = row;
            if (row != null) matched += 1;
        }
        var t_ms: []f32 = &.{};
        if (cv.key_kind == .us or cv.key_kind == .ms) {
            t_ms = try gpa.alloc(f32, @max(cv.rows, 1));
            const t0: f64 = if (cv.key_kind == .us) @floatFromInt(s.t0_us) else @as(f64, @floatFromInt(s.t0_us)) / 1000.0;
            const to_ms: f64 = if (cv.key_kind == .us) 1.0 / 1000.0 else 1.0;
            for (0..cv.rows) |k| t_ms[k] = @floatCast((cv.key[k] - t0) * to_ms);
        }
        s.csv.deinit(gpa);
        gpa.free(s.csv_row);
        gpa.free(s.csv_t_ms);
        s.csv = cv;
        s.csv_row = row_of;
        s.csv_t_ms = t_ms;
        s.csv_timed = t_ms.len > 0;
        gpa.free(s.csv_path);
        s.csv_path = owned;
        const how = [_][]const u8{ "row number", "seq", "t_us", "t_ms" };
        log.info("{s}: {d} metrics, {d} of {d} frames matched by {s}", .{
            path, cv.cols - @intFromBool(cv.key_col != null), matched, s.n, how[@backingInt(cv.key_kind)],
        });
    }

    pub const OpenError = error{ TooShort, NotARunLog, WrongVersion, BadHeader, NoRecords, FirstRecordInvalid, NoRows };

    pub fn openLog(gpa: Allocator, io: Io, path: []const u8) !Source {
        var s: Source = .{ .path = path };
        errdefer s.deinit(gpa, io);
        s.file = try Io.Dir.cwd().openFile(io, path, .{});
        const f = s.file.?;
        var block: [header_bytes]u8 align(8) = undefined;
        if (try f.readPositionalAll(io, &block, 0) != block.len) return error.TooShort;
        s.hdr = std.mem.bytesToValue(Header, block[0..@sizeOf(Header)]);
        const h = &s.hdr;
        if (h.magic != c.RUNLOG_MAGIC) return error.NotARunLog;
        if (h.version != c.RUNLOG_VERSION) {
            log.err("{s}: log version {d}, this viewer reads {d}", .{ path, h.version, c.RUNLOG_VERSION });
            return error.WrongVersion;
        }
        if (h.header_bytes < @sizeOf(Header) or h.telemetry_bytes < @sizeOf(Record) or
            h.record_bytes < h.telemetry_bytes + h.pixel_bytes or
            (h.pixel_bytes != 0 and h.pixel_bytes != @as(u32, h.width) * h.height)) return error.BadHeader;
        if (h.params_bytes != @sizeOf(c.line_params_t))
            log.warn("{s}: line_params_t is {d} bytes in the log, {d} here", .{ path, h.params_bytes, @sizeOf(c.line_params_t) });
        h.algo[h.algo.len - 1] = 0;
        h.note[h.note.len - 1] = 0;
        h.channel_count = @min(h.channel_count, c.RUNLOG_MAX_CHANNELS);
        for (h.channel[0..h.channel_count]) |*ch| ch[c.RUNLOG_NAME_LEN - 1] = 0;

        const size = try f.length(io);
        var max_n: u64 = if (size > h.header_bytes) (size - h.header_bytes) / h.record_bytes else 0;
        if (h.record_count != 0) max_n = @min(max_n, h.record_count);
        if (max_n == 0) return error.NoRecords;
        s.rec = try gpa.alloc(Record, max_n);
        s.t_ms = try gpa.alloc(f32, max_n);
        s.scratch = try gpa.alloc(u8, @max(h.pixel_bytes, 1));

        const tag: u16 = @truncate(h.run_id);
        for (s.rec, 0..) |*r, i| {
            const bytes = std.mem.asBytes(r);
            const got = f.readPositionalAll(io, bytes, c.runlog_record_offset(h, @intCast(i))) catch 0;
            if (got != bytes.len or r.magic != c.RUNLOG_RECORD_MAGIC or r.seq != i or r.run_tag != tag) break;
            s.n += 1;
        }
        if (s.n == 0) return error.FirstRecordInvalid;
        if (s.n < max_n) log.warn("{s}: {d} valid records (of {d} expected)", .{ path, s.n, max_n });
        s.t0_us = s.rec[0].t_us;
        for (s.rec[0..s.n], s.t_ms[0..s.n]) |r, *t| t.* = @as(f32, @floatFromInt(r.t_us -% s.t0_us)) / 1000.0;
        return s;
    }

    pub fn openCsv(gpa: Allocator, io: Io, path: []const u8) !Source {
        var s: Source = .{ .kind = .csv, .path = path };
        errdefer s.deinit(gpa, io);
        s.csv = try csv.load(gpa, io, path);
        s.csv_path = try gpa.dupe(u8, path);
        const cv = &s.csv;
        if (cv.rows == 0) return error.NoRows;
        s.rec = try gpa.alloc(Record, cv.rows);
        @memset(s.rec, std.mem.zeroes(Record));
        s.t_ms = try gpa.alloc(f32, cv.rows);
        s.csv_row = try gpa.alloc(?usize, cv.rows);
        const timed = cv.key_kind == .us or cv.key_kind == .ms;
        s.time_is_rows = timed == false;
        const k0: f64 = if (timed) cv.key[0] else 0;
        const per_ms: f64 = if (cv.key_kind == .us) 1000.0 else 1.0;
        for (s.rec, s.t_ms, s.csv_row, cv.key[0..cv.rows], 0..) |*r, *t, *row, key, i| {
            r.magic = c.RUNLOG_RECORD_MAGIC;
            r.seq = @intCast(i);
            const ms: f64 = if (timed and std.math.isNan(key) == false) (key - k0) / per_ms else @floatFromInt(i);
            t.* = @floatCast(ms);
            r.t_us = @intFromFloat(@max(ms * 1000.0, 0));
            row.* = i;
        }
        s.n = cv.rows;
        log.info("{s}: {d} metrics, {d} rows (no frames)", .{ path, cv.cols - @intFromBool(cv.key_col != null), cv.rows });
        return s;
    }

    pub fn initLive(cap: usize, channels: []const []const u8) Source {
        var s: Source = .{ .kind = .live, .cap = cap, .path = "live" };
        s.hdr.channel_count = @intCast(channels.len);
        for (channels, 0..) |name, i| copyName(&s.hdr.channel[i], name);
        return s;
    }

    fn liveAlloc(s: *Source, gpa: Allocator, w: u16, h: u16) !void {
        gpa.free(s.rec);
        gpa.free(s.t_ms);
        gpa.free(s.ring_px);
        s.rec = &.{};
        s.t_ms = &.{};
        s.ring_px = &.{};
        s.n = 0;
        s.head = 0;
        s.rec = try gpa.alloc(Record, s.cap);
        s.t_ms = try gpa.alloc(f32, s.cap);
        s.ring_px = try gpa.alloc(u8, s.cap * @as(usize, w) * h);
        const old = s.hdr;
        s.hdr = std.mem.zeroes(Header);
        const hd = &s.hdr;
        hd.magic = c.RUNLOG_MAGIC;
        hd.version = c.RUNLOG_VERSION;
        hd.header_bytes = header_bytes;
        hd.telemetry_bytes = c.RUNLOG_TELEMETRY_BYTES;
        hd.pixel_bytes = @as(u32, w) * h;
        hd.record_bytes = c.runlog_record_bytes(hd.pixel_bytes);
        hd.width = w;
        hd.height = h;
        hd.params_bytes = @sizeOf(c.line_params_t);
        hd.channel_count = old.channel_count;
        hd.channel = old.channel;
    }

    pub fn push(s: *Source, gpa: Allocator, px: []const u8, w: u16, h: u16, rec: Record) !void {
        if (s.ring_px.len == 0 or w != s.hdr.width or h != s.hdr.height) {
            try s.liveAlloc(gpa, w, h);
            s.t0_us = rec.t_us;
        }
        const sl = if (s.n < s.cap) (s.head + s.n) % s.cap else s.head;
        if (s.n < s.cap) s.n += 1 else s.head = (s.head + 1) % s.cap;
        if (s.scratch_of == sl) s.scratch_of = null;
        s.rec[sl] = rec;
        s.rec[sl].magic = c.RUNLOG_RECORD_MAGIC;
        s.rec[sl].seq = s.next_seq;
        s.next_seq += 1;
        s.t_ms[sl] = @as(f32, @floatFromInt(rec.t_us -% s.t0_us)) / 1000.0;
        const pb = s.hdr.pixel_bytes;
        @memcpy(s.ring_px[sl * pb ..][0..pb], px[0..pb]);
    }

    pub fn save(s: *Source, gpa: Allocator, io: Io, path: []const u8, first: usize, last: usize, opts: SaveOptions) !void {
        if (s.n == 0 or last >= s.n or first > last) return error.EmptyRange;
        const f = try Io.Dir.cwd().createFile(io, path, .{});
        defer f.close(io);
        var hd = s.hdr;
        hd.record_count = @intCast(last - first + 1);
        if (opts.algo) |a| copyName(&hd.algo, a);
        if (opts.params) |p| hd.params = p.*;
        if (opts.note) |nt| copyName(&hd.note, nt);
        var block: [header_bytes]u8 align(8) = @splat(0);
        @memcpy(block[0..@sizeOf(Header)], std.mem.asBytes(&hd));
        try f.writePositionalAll(io, &block, 0);
        var off: u64 = block.len;
        const buf = try gpa.alloc(u8, hd.record_bytes);
        defer gpa.free(buf);
        for (first..last + 1) |i| {
            @memset(buf, 0);
            var r = s.recAt(i).*;
            r.seq = @intCast(i - first);
            if (s.pixels(io, i)) |px| {
                @memcpy(buf[hd.telemetry_bytes..][0..px.len], px);
            } else {
                r.flags &= ~f_pixels;
            }
            @memcpy(buf[0..@sizeOf(Record)], std.mem.asBytes(&r));
            try f.writePositionalAll(io, buf, off);
            off += buf.len;
        }
    }
};

fn nearestRow(cv: *const csv.Csv, j: *usize, t: f64, max_diff: f64) ?usize {
    while (j.* + 1 < cv.rows and (std.math.isNan(cv.key[j.* + 1]) or cv.key[j.* + 1] <= t)) j.* += 1;
    var best: ?usize = null;
    var k = j.*;
    while (k <= j.* + 1 and k < cv.rows) : (k += 1) {
        if (std.math.isNan(cv.key[k])) continue;
        if (best == null or @abs(cv.key[k] - t) < @abs(cv.key[best.?] - t)) best = k;
    }
    if (best) |b| if (@abs(cv.key[b] - t) <= max_diff) return b;
    return null;
}

pub fn copyName(dst: []u8, src: []const u8) void {
    @memset(dst, 0);
    const n = @min(src.len, dst.len - 1);
    @memcpy(dst[0..n], src[0..n]);
}
