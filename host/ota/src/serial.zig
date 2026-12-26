const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const Io = std.Io;

pub const Port = struct {
    file: Io.File,

    /// Raw mode, with empty buffers.
    pub fn open(io: Io, path: []const u8) !Port {
        const f = try Io.Dir.cwd().openFile(io, path, .{ .mode = .read_write });
        errdefer f.close(io);
        var tio = try posix.tcgetattr(f.handle);
        tio.iflag = .{};
        tio.oflag.OPOST = false;
        tio.lflag.ECHO = false;
        tio.lflag.ECHONL = false;
        tio.lflag.ICANON = false;
        tio.lflag.ISIG = false;
        tio.lflag.IEXTEN = false;
        tio.cflag.CSIZE = .CS8;
        tio.cflag.PARENB = false;
        tio.cc[@backingInt(linux.V.MIN)] = 1;
        tio.cc[@backingInt(linux.V.TIME)] = 0;
        try posix.tcsetattr(f.handle, .NOW, tio);
        _ = linux.ioctl(f.handle, linux.T.CFLSH, 2);
        return .{ .file = f };
    }

    pub fn close(p: Port, io: Io) void {
        p.file.close(io);
    }

    pub fn write(p: Port, io: Io, bytes: []const u8) !void {
        p.file.writeStreamingAll(io, bytes) catch return error.PortClosed;
    }

    /// Whatever has arrived, waiting up to `ms` for the first byte. Empty if nothing came.
    pub fn read(p: Port, buf: []u8, ms: i32) ![]u8 {
        var pfd = [_]posix.pollfd{.{ .fd = p.file.handle, .events = posix.POLL.IN, .revents = 0 }};
        if (try posix.poll(&pfd, ms) == 0) return buf[0..0];
        const n = posix.read(p.file.handle, buf) catch return error.PortClosed;
        if (n == 0) return error.PortClosed;
        return buf[0..n];
    }
};
