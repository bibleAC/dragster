const std = @import("std");
const rl = @import("raylib");
const rlgl = @import("rlgl");
const fmt = @import("fmt.zig");
const tune = @import("tune.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.video);

pub const IRect = struct { x: i32, y: i32, w: i32, h: i32 };

const Sink = union(enum) {
    ffmpeg: struct { child: std.process.Child, buf: []u8 },
    bmp,
};

pub const Export = struct {
    first: usize,
    last: usize,
    cur: usize,
    rect: IRect,
    sink: Sink = .bmp,
    out: fmt.Text(256) = .{},
    written: usize = 0,
    warned: bool = false,

    pub fn start(gpa: Allocator, io: Io, base: []const u8, first: usize, last: usize, rect_in: IRect, fps_in: f32) !Export {
        try tune.ensureDir(io, "exports");
        var rect = rect_in;
        rect.w &= ~@as(i32, 1);
        rect.h &= ~@as(i32, 1);
        if (rect.w < 16 or rect.h < 16) return error.TooSmall;
        const fps = std.math.clamp(fps_in, 1, 240);
        var x: Export = .{ .first = first, .last = last, .cur = first, .rect = rect };

        nextName(&x.out, io, base, ".mp4");
        var size_buf: [32]u8 = undefined;
        var rate_buf: [32]u8 = undefined;
        const size = fmt.str(&size_buf, "{d}x{d}", .{ rect.w, rect.h });
        const rate = fmt.str(&rate_buf, "{d:.3}", .{fps});
        if (std.process.spawn(io, .{
            .argv = &.{ "ffmpeg", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", size, "-framerate", rate, "-i", "-", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "18", "-movflags", "+faststart", x.out.slice() },
            .stdin = .pipe,
        })) |child| {
            x.sink = .{ .ffmpeg = .{ .child = child, .buf = &.{} } };
            x.sink.ffmpeg.buf = gpa.alloc(u8, @as(usize, @intCast(rect.w)) * @as(usize, @intCast(rect.h)) * 4) catch |err| {
                x.finish(gpa, io, .failed);
                return err;
            };
        } else |err| {
            nextName(&x.out, io, base, "");
            try tune.ensureDir(io, x.out.slice());
            log.warn("ffmpeg not started ({t}): writing BMP frames to {s}/", .{ err, x.out.slice() });
        }
        log.info("exporting {d} frames ({d}x{d}, {d:.1} fps) to {s} ...", .{ last - first + 1, rect.w, rect.h, fps, x.out.slice() });
        return x;
    }

    pub fn done(x: *const Export, n: usize) bool {
        return x.cur > x.last or x.cur >= n;
    }

    pub fn frame(x: *Export, io: Io) !void {
        rlgl.rlDrawRenderBatchActive();
        var shot = rl.LoadImageFromScreen();
        defer rl.UnloadImage(shot);
        if (shot.data == null) return error.ReadBack;
        const r = x.rect;
        switch (x.sink) {
            .ffmpeg => |f| {
                const cw: usize = @intCast(@max(0, @min(r.w, shot.width - r.x)));
                const ch: usize = @intCast(@max(0, @min(r.h, shot.height - r.y)));
                if ((cw != r.w or ch != r.h) and x.warned == false) {
                    log.warn("read back {d}x{d} of {d}x{d}; padding with black", .{ cw, ch, r.w, r.h });
                    x.warned = true;
                }
                @memset(f.buf, 0);
                const src: [*]const u8 = @ptrCast(shot.data);
                const row: usize = @intCast(r.w * 4);
                const sw: usize = @intCast(shot.width);
                const x0: usize = @intCast(r.x);
                const y0: usize = @intCast(r.y);
                for (0..ch) |y| {
                    const so = ((y0 + y) * sw + x0) * 4;
                    @memcpy(f.buf[y * row ..][0 .. cw * 4], src[so..][0 .. cw * 4]);
                }
                try f.child.stdin.?.writeStreamingAll(io, f.buf);
            },
            .bmp => {
                rl.ImageCrop(&shot, .{ .x = @floatFromInt(r.x), .y = @floatFromInt(r.y), .width = @floatFromInt(r.w), .height = @floatFromInt(r.h) });
                var nb: [300:0]u8 = undefined;
                const name = try std.fmt.bufPrintSentinel(&nb, "{s}/frame_{d:0>5}.bmp", .{ x.out.slice(), x.written }, 0);
                if (rl.ExportImage(shot, name.ptr) == false) return error.WriteFailed;
            },
        }
        x.written += 1;
    }

    pub const End = enum { finished, cancelled, failed };

    pub fn finish(x: *Export, gpa: Allocator, io: Io, how: End) void {
        var end = how;
        switch (x.sink) {
            .ffmpeg => |*f| {
                f.child.stdin.?.close(io);
                f.child.stdin = null;
                const term = f.child.wait(io) catch null;
                if (end == .finished and (term == null or term.?.success() == false)) end = .failed;
                gpa.free(f.buf);
            },
            .bmp => {},
        }
        switch (end) {
            .finished => log.info("exported {s} ({d} frames)", .{ x.out.slice(), x.written }),
            .cancelled => log.info("export cancelled: {s} ({d} frames)", .{ x.out.slice(), x.written }),
            .failed => log.err("export to {s} failed", .{x.out.slice()}),
        }
    }
};

fn nextName(out: *fmt.Text(256), io: Io, base: []const u8, ext: []const u8) void {
    for (0..1000) |i| {
        out.print("exports/{s}_{d:0>3}{s}", .{ base, i, ext });
        Io.Dir.cwd().access(io, out.slice(), .{}) catch return;
    }
}
