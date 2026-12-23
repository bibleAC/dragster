const std = @import("std");

pub fn str(buf: []u8, comptime f: []const u8, args: anytype) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.print(f, args) catch {};
    return w.buffered();
}

pub fn signed(buf: []u8, v: f32, comptime prec: u8) []const u8 {
    const spec = std.fmt.comptimePrint("{{s}}{{d:.{d}}}", .{prec});
    return str(buf, spec, .{ if (v >= 0 or std.math.isNan(v)) "+" else "-", @abs(v) });
}

pub fn value(buf: []u8, v: f32) []const u8 {
    if (std.math.isNan(v)) return "-";
    const a = @abs(v);
    if (a >= 1e5) return str(buf, "{e:.2}", .{v});
    if (a >= 100) return str(buf, "{d:.0}", .{v});
    if (a >= 10) return str(buf, "{d:.1}", .{v});
    return str(buf, "{d:.2}", .{v});
}

pub fn clip(s: []const u8, n: anytype) []const u8 {
    const m: usize = if (n < 1) 1 else @intCast(n);
    return s[0..@min(s.len, m)];
}

pub fn baseName(path: []const u8) []const u8 {
    const b = std.fs.path.basename(path);
    const dot = std.mem.indexOfScalar(u8, b, '.') orelse b.len;
    return b[0..dot];
}

pub fn stem(path: []const u8) []const u8 {
    const slash = std.mem.lastIndexOfScalar(u8, path, '/');
    const dot = std.mem.lastIndexOfScalar(u8, path, '.') orelse return path;
    if (slash) |s| if (dot < s) return path;
    return path[0..dot];
}

pub fn Text(comptime cap: usize) type {
    return struct {
        buf: [cap]u8 = undefined,
        len: usize = 0,

        const Self = @This();

        pub fn init(s: []const u8) Self {
            var t: Self = .{};
            t.set(s);
            return t;
        }

        pub fn set(t: *Self, s: []const u8) void {
            t.len = @min(s.len, cap);
            @memcpy(t.buf[0..t.len], s[0..t.len]);
        }

        pub fn print(t: *Self, comptime f: []const u8, args: anytype) void {
            t.len = str(&t.buf, f, args).len;
        }

        pub fn slice(t: *const Self) []const u8 {
            return t.buf[0..t.len];
        }

        pub fn isEmpty(t: *const Self) bool {
            return t.len == 0;
        }
    };
}
