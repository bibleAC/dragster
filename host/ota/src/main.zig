//! Sends a firmware.hex to the Teensy over a serial port. The protocol is the C
//! code in lib/packet and lib/ota; this is the part around it.

const std = @import("std");
const c = @import("c");
const ihex = @import("ihex.zig");
const Port = @import("serial.zig").Port;

const Io = std.Io;

const usage =
    \\usage: ota <port> [firmware.hex]
    \\       default: firmware/.pio/build/teensy41/firmware.hex
    \\
;
const default_hex = "firmware/.pio/build/teensy41/firmware.hex";

const flash_base = 0x60000000;
const flash_max = 0x7C0000; // the EEPROM emulation starts here
const quiet_ms = 50; // no bytes for this long: restart the parser

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var buf: [512]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buf);
    const out = &stdout.interface;

    if (args.len < 2 or args.len > 3 or std.mem.startsWith(u8, args[1], "-")) {
        try out.writeAll(usage);
        try out.flush();
        std.process.exit(2);
    }
    const port_path = args[1];
    const hex_path = if (args.len > 2) args[2] else default_hex;

    const image = try loadImage(io, arena, hex_path);
    const port = Port.open(io, port_path) catch |err| fatal("{s}: {t}", .{ port_path, err });
    defer port.close(io);

    try out.print("{s}: {d} bytes, to {s}\n", .{ hex_path, image.len, port_path });
    const failure = send(io, port, image, out) catch |err| switch (err) {
        error.PortClosed => "the port was closed",
        else => return err,
    };
    try out.writeAll("\n");
    try out.flush();
    if (failure) |why| fatal("update failed: {s}", .{why});
}

fn fatal(comptime format: []const u8, args: anytype) noreturn {
    std.debug.print("ota: " ++ format ++ "\n", args);
    std.process.exit(1);
}

fn loadImage(io: Io, arena: std.mem.Allocator, path: []const u8) ![]u8 {
    const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(32 << 20)) catch |err| fatal("{s}: {t}", .{ path, err });
    const flash = try arena.alloc(u8, flash_max);
    const image = ihex.parse(text, flash_base, flash) catch |err| fatal("{s}: {s}", .{ path, ihex.describe(err) });
    if (!std.mem.startsWith(u8, image, "FCFB")) fatal("{s}: not a Teensy 4 firmware", .{path});
    return image;
}

fn nowMs(io: Io) i64 {
    return @intCast(@divTrunc(Io.Clock.awake.now(io).nanoseconds, std.time.ns_per_ms));
}

/// Returns null when the Teensy has the image, otherwise why it failed.
fn send(io: Io, port: Port, image: []const u8, out: *Io.Writer) !?[]const u8 {
    var tx: c.ota_tx_t = undefined;
    c.ota_tx_init(&tx, image.ptr, @intCast(image.len));
    var parser: c.packet_parser_t = std.mem.zeroes(c.packet_parser_t);
    c.packet_parser_init(&parser);

    const start = nowMs(io);
    var last_byte = start;
    var shown: ?u8 = null;
    var resent: u32 = 0;

    while (tx.state != c.OTA_TX_DONE and tx.state != c.OTA_TX_FAILED) {
        var pkt: c.packet_t = undefined;
        if (c.ota_tx_poll(&tx, @truncate(@as(u64, @intCast(nowMs(io)))), &pkt)) {
            if (tx.tries > 1) resent += 1;
            var bytes: [c.PACKET_MAX_BYTES]u8 = undefined;
            try port.write(io, bytes[0..c.packet_encode(&bytes, &pkt)]);
        }

        var buf: [256]u8 = undefined;
        const got = try port.read(&buf, 10);
        if (got.len > 0) last_byte = nowMs(io);
        for (got) |byte| {
            if (c.packet_parse(&parser, byte)) c.ota_tx_reply(&tx, &parser.pkt);
        }
        if (nowMs(io) - last_byte > quiet_ms) c.packet_parser_init(&parser);

        const percent: u8 = @intCast(@min(100, @as(u64, tx.next) * c.OTA_CHUNK * 100 / image.len));
        if (shown == null or shown.? != percent) {
            shown = percent;
            if (tx.state == c.OTA_TX_START) try out.writeAll("erasing ...") else try out.print("\r{d:3} %      ", .{percent});
            try out.flush();
        }
    }

    if (tx.state == c.OTA_TX_FAILED) return reason(tx.@"error");
    const s = @as(f64, @floatFromInt(nowMs(io) - start)) / 1000;
    try out.print("\rdone in {d:.1} s, {d} packets sent again", .{ s, resent });
    return null;
}

fn reason(err: u8) []const u8 {
    return switch (err) {
        c.OTA_ERR_STATE => "the Teensy lost track of the update, start again",
        c.OTA_ERR_BUSY => "the Teensy refused: the car is not ready to be updated",
        c.OTA_ERR_LEN, c.OTA_ERR_SEQ => "the Teensy got a wrong packet",
        c.OTA_ERR_SIZE => "the firmware is too big for the space on the Teensy",
        c.OTA_ERR_FLASH => "the Teensy could not write its flash",
        c.OTA_ERR_CRC => "the image on the Teensy is damaged",
        c.OTA_ERR_TIMEOUT => "no answer from the Teensy",
        else => "unknown error",
    };
}
