const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const camctl = @import("camctl.zig");
const fmt = @import("fmt.zig");

const Io = std.Io;
const frame_max_dim = 4096;
const max_skip = 1 << 20;
const timeout_ms = 1000;
const cam_poll_ms = 250;
const cam_timeout_ms = 200;

pub const Frame = struct {
    w: u16 = 0,
    h: u16 = 0,
    pixels: []u8 = &.{},

    pub fn deinit(f: *Frame, gpa: std.mem.Allocator) void {
        gpa.free(f.pixels);
        f.* = .{};
    }
};

pub const Port = struct {
    file: Io.File,

    pub fn open(io: Io, path: []const u8) !Port {
        const f = try Io.Dir.cwd().openFile(io, path, .{ .mode = .read_write });
        errdefer f.close(io);
        var tio = try posix.tcgetattr(f.handle);
        tio.iflag.IGNBRK = false;
        tio.iflag.BRKINT = false;
        tio.iflag.PARMRK = false;
        tio.iflag.ISTRIP = false;
        tio.iflag.INLCR = false;
        tio.iflag.IGNCR = false;
        tio.iflag.ICRNL = false;
        tio.iflag.IXON = false;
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
        const p: Port = .{ .file = f };
        p.flush();
        return p;
    }

    pub fn close(p: Port, io: Io) void {
        p.file.close(io);
    }

    pub fn flush(p: Port) void {
        _ = linux.ioctl(p.file.handle, linux.T.CFLSH, 2);
    }

    pub fn flushInput(p: Port) void {
        _ = linux.ioctl(p.file.handle, linux.T.CFLSH, 0);
    }

    fn readAll(p: Port, buf: []u8, ms: i32) !void {
        var got: usize = 0;
        while (got < buf.len) {
            var pfd = [_]posix.pollfd{.{ .fd = p.file.handle, .events = posix.POLL.IN, .revents = 0 }};
            if (try posix.poll(&pfd, ms) == 0) return error.Timeout;
            const r = try posix.read(p.file.handle, buf[got..]);
            if (r == 0) return error.Closed;
            got += r;
        }
    }

    fn findMagic(p: Port, magic: *const [4]u8, ms: i32) !void {
        var window: [4]u8 = @splat(0);
        var seen: usize = 0;
        for (0..max_skip) |_| {
            var ch: [1]u8 = undefined;
            try p.readAll(&ch, ms);
            std.mem.copyForwards(u8, window[0..3], window[1..4]);
            window[3] = ch[0];
            seen = @min(seen + 1, 4);
            if (seen == 4 and std.mem.eql(u8, &window, magic)) return;
        }
        return error.NotFound;
    }

    pub fn getFrame(p: Port, gpa: std.mem.Allocator, io: Io, f: *Frame) LinkError!void {
        p.file.writeStreamingAll(io, "c") catch return error.WriteFailed;
        p.findMagic("FRM1", timeout_ms) catch return error.NoFrame;
        var hdr: [8]u8 = undefined;
        p.readAll(&hdr, timeout_ms) catch return error.HeaderIncomplete;
        const w = std.mem.readInt(u16, hdr[0..2], .little);
        const h = std.mem.readInt(u16, hdr[2..4], .little);
        const len = std.mem.readInt(u32, hdr[4..8], .little);
        if (w == 0 or h == 0 or w > frame_max_dim or h > frame_max_dim or len != @as(u32, w) * h) return error.BadHeader;
        if (f.pixels.len < len) f.pixels = try gpa.realloc(f.pixels, len);
        p.readAll(f.pixels[0..len], timeout_ms) catch return error.DataIncomplete;
        f.w = w;
        f.h = h;
    }

    pub fn reg(p: Port, io: Io, write_it: bool, r: u8, val_in: u8) LinkError!u8 {
        const cmd = [3]u8{ if (write_it) 'w' else 'r', r, val_in };
        p.file.writeStreamingAll(io, cmd[0..if (write_it) 3 else 2]) catch return error.WriteFailed;
        p.findMagic("REG1", cam_timeout_ms) catch return error.NoAnswer;
        var rep: [3]u8 = undefined;
        p.readAll(&rep, cam_timeout_ms) catch return error.AnswerIncomplete;
        if (rep[0] != r) return error.WrongRegister;
        if (rep[2] == 0) return error.Refused;
        return rep[1];
    }
};

pub const LinkError = error{ WriteFailed, NoFrame, HeaderIncomplete, BadHeader, OutOfMemory, DataIncomplete, NoAnswer, AnswerIncomplete, WrongRegister, Refused };

pub fn describe(err: LinkError) []const u8 {
    return switch (err) {
        error.WriteFailed => "write failed (Teensy disconnected?)",
        error.NoFrame => "no frame received (no \"FRM1\" from the Teensy)",
        error.HeaderIncomplete => "frame header incomplete",
        error.BadHeader => "bad frame header",
        error.OutOfMemory => "out of memory",
        error.DataIncomplete => "frame data incomplete",
        error.NoAnswer => "no answer (firmware without camera control?)",
        error.AnswerIncomplete => "register answer incomplete",
        error.WrongRegister => "answer for another register",
        error.Refused => "the Teensy refused the register",
    };
}

pub const Shared = struct {
    port: []const u8,
    running: std.atomic.Value(bool) = .init(true),
    lock: Io.Mutex = .init,
    latest: Frame = .{},
    fresh: bool = false,
    status: fmt.Text(128) = .{},
    cam_on: bool = false,
    cam_ops: [camctl.max_ops]camctl.Op = undefined,
    n_cam_ops: usize = 0,
    cam_reg: [256]u8 = @splat(0),
    cam_have: [256]bool = @splat(false),
    cam_err: fmt.Text(96) = .{},

    fn setStatus(s: *Shared, io: Io, msg: []const u8) void {
        s.lock.lockUncancelable(io);
        defer s.lock.unlock(io);
        s.status.set(msg);
    }
};

fn nowMs(io: Io) i64 {
    return @intCast(@divTrunc(Io.Clock.awake.now(io).nanoseconds, std.time.ns_per_ms));
}

fn camExchange(s: *Shared, io: Io, p: Port, last_poll: *i64) void {
    var ops: [camctl.max_ops]camctl.Op = undefined;
    s.lock.lockUncancelable(io);
    const n_ops = s.n_cam_ops;
    const on = s.cam_on and s.cam_err.isEmpty();
    @memcpy(ops[0..n_ops], s.cam_ops[0..n_ops]);
    s.n_cam_ops = 0;
    s.lock.unlock(io);
    if (on == false and n_ops == 0) return;

    var got: [256]u8 = undefined;
    var have: [256]bool = @splat(false);
    var err: ?LinkError = null;
    for (ops[0..n_ops]) |o| {
        got[o.reg] = p.reg(io, true, o.reg, o.val) catch |e| {
            err = e;
            break;
        };
        have[o.reg] = true;
    }
    const now = nowMs(io);
    if (on and err == null and now - last_poll.* >= cam_poll_ms) {
        last_poll.* = now;
        for (camctl.poll_regs) |r| {
            got[r] = p.reg(io, false, r, 0) catch |e| {
                err = e;
                break;
            };
            have[r] = true;
        }
    }
    if (err != null) p.flushInput();

    s.lock.lockUncancelable(io);
    defer s.lock.unlock(io);
    for (0..256) |r| {
        if (have[r] == false) continue;
        var pending = false;
        for (s.cam_ops[0..s.n_cam_ops]) |o| pending = pending or o.reg == r;
        if (pending) continue;
        s.cam_reg[r] = got[r];
        s.cam_have[r] = true;
    }
    if (err) |e| s.cam_err.set(describe(e));
}

pub fn thread(s: *Shared, gpa: std.mem.Allocator, io: Io) void {
    var buf: Frame = .{};
    defer buf.deinit(gpa);
    var port: ?Port = null;
    var msg: [160]u8 = undefined;
    var cam_poll: i64 = 0;
    while (s.running.load(.acquire)) {
        const p = port orelse blk: {
            const np = Port.open(io, s.port) catch {
                s.setStatus(io, fmt.str(&msg, "waiting for {s} ...", .{s.port}));
                io.sleep(.fromMilliseconds(500), .awake) catch {};
                continue;
            };
            port = np;
            s.setStatus(io, "connected");
            s.lock.lockUncancelable(io);
            s.cam_have = @splat(false);
            s.cam_err = .{};
            s.lock.unlock(io);
            break :blk np;
        };
        p.getFrame(gpa, io, &buf) catch |err| {
            s.setStatus(io, describe(err));
            p.close(io);
            port = null;
            io.sleep(.fromMilliseconds(200), .awake) catch {};
            continue;
        };
        s.lock.lockUncancelable(io);
        std.mem.swap(Frame, &s.latest, &buf);
        s.fresh = true;
        s.status.print("streaming from {s}", .{s.port});
        s.lock.unlock(io);
        camExchange(s, io, p, &cam_poll);
    }
    if (port) |p| p.close(io);
}
