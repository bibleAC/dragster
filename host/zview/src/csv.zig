const std = @import("std");

pub const name_len = 32;
const max_cols = 256;

pub const Key = enum { none, seq, us, ms };

pub const Csv = struct {
    cols: usize = 0,
    rows: usize = 0,
    names: [][name_len]u8 = &.{},
    v: []f32 = &.{},
    key: []f64 = &.{},
    key_col: ?usize = null,
    key_kind: Key = .none,

    pub fn name(cv: *const Csv, col: usize) []const u8 {
        return std.mem.sliceTo(&cv.names[col], 0);
    }

    pub fn get(cv: *const Csv, row: ?usize, col: usize) f32 {
        const r = row orelse return std.math.nan(f32);
        if (r >= cv.rows or col >= cv.cols) return std.math.nan(f32);
        return cv.v[r * cv.cols + col];
    }

    pub fn deinit(cv: *Csv, gpa: std.mem.Allocator) void {
        gpa.free(cv.names);
        gpa.free(cv.v);
        gpa.free(cv.key);
        cv.* = .{};
    }
};

fn detectSep(line: []const u8) u8 {
    var best: u8 = ',';
    var best_n: usize = 0;
    for ([_]u8{ ',', ';', '\t' }) |s| {
        const n = std.mem.count(u8, line, &.{s});
        if (n > best_n) {
            best_n = n;
            best = s;
        }
    }
    return best;
}

fn clean(field: []const u8) []const u8 {
    var f = std.mem.trim(u8, field, " \t\r");
    if (f.len >= 2 and (f[0] == '"' or f[0] == '\'') and f[f.len - 1] == f[0]) f = f[1 .. f.len - 1];
    return f;
}

fn skipLine(line: []const u8) bool {
    const t = std.mem.trimStart(u8, line, " \t\r");
    return t.len == 0 or t[0] == '#';
}

fn keyKind(n: []const u8) Key {
    for ([_][]const u8{ "seq", "record", "frame_idx", "index" }) |k| if (std.ascii.eqlIgnoreCase(n, k)) return .seq;
    for ([_][]const u8{ "t_us", "micros", "time_us" }) |k| if (std.ascii.eqlIgnoreCase(n, k)) return .us;
    for ([_][]const u8{ "t_ms", "millis", "time_ms" }) |k| if (std.ascii.eqlIgnoreCase(n, k)) return .ms;
    return .none;
}

pub fn load(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !Csv {
    const data = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
    defer gpa.free(data);

    var cv: Csv = .{};
    errdefer cv.deinit(gpa);
    var names: std.ArrayList([name_len]u8) = .empty;
    defer names.deinit(gpa);
    var vals: std.ArrayList(f32) = .empty;
    defer vals.deinit(gpa);
    var keys: std.ArrayList(f64) = .empty;
    defer keys.deinit(gpa);

    var sep: u8 = ',';
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw| {
        if (skipLine(raw)) continue;
        const line = std.mem.trimEnd(u8, raw, "\r");
        sep = detectSep(line);
        var fields = std.mem.splitScalar(u8, line, sep);
        while (fields.next()) |f| {
            if (names.items.len >= max_cols) break;
            const field = clean(f);
            var nm = std.mem.zeroes([name_len]u8);
            const shown = if (field.len > 0) field else "?";
            const n = @min(shown.len, name_len - 1);
            @memcpy(nm[0..n], shown[0..n]);
            if (cv.key_col == null and keyKind(field) != .none) {
                cv.key_col = names.items.len;
                cv.key_kind = keyKind(field);
            }
            try names.append(gpa, nm);
        }
        break;
    }
    if (names.items.len == 0) return error.NoHeader;
    cv.cols = names.items.len;

    while (lines.next()) |raw| {
        if (skipLine(raw)) continue;
        const line = std.mem.trimEnd(u8, raw, "\r");
        var fields = std.mem.splitScalar(u8, line, sep);
        var key = std.math.nan(f64);
        for (0..cv.cols) |col| {
            var v = std.math.nan(f32);
            if (fields.next()) |f| {
                if (std.fmt.parseFloat(f64, clean(f))) |d| {
                    v = @floatCast(d);
                    if (cv.key_col == col) key = d;
                } else |_| {}
            }
            try vals.append(gpa, v);
        }
        try keys.append(gpa, key);
        cv.rows += 1;
    }
    cv.names = try names.toOwnedSlice(gpa);
    cv.v = try vals.toOwnedSlice(gpa);
    cv.key = try keys.toOwnedSlice(gpa);
    return cv;
}
