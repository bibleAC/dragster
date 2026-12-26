//! Reads an Intel HEX file, such as PlatformIO's firmware.hex, into a flat image.
//!
//! Each line is `:LLAAAATT<data>CC` in hex: length, address, type, data, checksum.

const std = @import("std");

pub const Error = error{
    NoColon,
    BadDigit,
    BadLength,
    BadChecksum,
    UnknownRecord,
    OutOfRange,
    NoData,
    CutShort,
};

/// Address `base + i` goes to `out[i]`. Bytes the file doesn't set are 0xFF, like
/// erased flash. Returns the part of `out` up to the last data byte.
pub fn parse(text: []const u8, base: u32, out: []u8) Error![]u8 {
    @memset(out, 0xFF);
    var end: usize = 0;
    var upper: u32 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) continue;
        if (line[0] != ':') return error.NoColon;

        var buf: [5 + 255]u8 = undefined;
        const rec = std.fmt.hexToBytes(&buf, line[1..]) catch |err| return switch (err) {
            error.InvalidCharacter => error.BadDigit,
            error.InvalidLength, error.NoSpaceLeft => error.BadLength,
        };
        if (rec.len < 5 or rec.len != 5 + @as(usize, rec[0])) return error.BadLength;
        var sum: u8 = 0;
        for (rec) |b| sum +%= b;
        if (sum != 0) return error.BadChecksum;

        const data = rec[4 .. rec.len - 1];
        switch (rec[3]) {
            0 => {
                const addr = @as(u64, upper) << 16 | std.mem.readInt(u16, rec[1..3], .big);
                if (addr < base or addr - base + data.len > out.len) return error.OutOfRange;
                const at: usize = @intCast(addr - base);
                @memcpy(out[at..][0..data.len], data);
                end = @max(end, at + data.len);
            },
            1 => return if (end == 0) error.NoData else out[0..end],
            4 => {
                if (data.len != 2) return error.BadLength;
                upper = std.mem.readInt(u16, data[0..2], .big);
            },
            3, 5 => {}, // start address
            else => return error.UnknownRecord,
        }
    }
    return error.CutShort;
}

pub fn describe(err: Error) []const u8 {
    return switch (err) {
        error.NoColon, error.BadDigit => "not a HEX file",
        error.BadLength, error.BadChecksum => "a line is damaged",
        error.UnknownRecord => "unknown record type",
        error.OutOfRange => "has data outside the Teensy 4.1's program flash",
        error.NoData => "has no data",
        error.CutShort => "cut short, the end record is missing",
    };
}

const testing = std.testing;
const eof = ":00000001FF\n";
const at_flash = ":0200000460009A\n";

fn expectImage(want: []const u8, text: []const u8) !void {
    var out: [64]u8 = undefined;
    try testing.expectEqualSlices(u8, want, try parse(text, 0x60000000, &out));
}

fn expectFail(want: Error, text: []const u8) !void {
    var out: [64]u8 = undefined;
    try testing.expectError(want, parse(text, 0x60000000, &out));
}

test "data, gaps and line endings" {
    try expectImage(&.{ 1, 2 }, at_flash ++ ":020000000102FB\n" ++ eof);
    try expectImage(&.{ 1, 2 }, ":0200000460009a\r\n\r\n:020000000102fb\r\n:00000001ff");
    try expectImage(&.{ 1, 0xFF, 0xFF, 2 }, at_flash ++ ":0100030002FA\n:0100000001FE\n" ++ eof);
    try expectImage(&.{1}, at_flash ++ ":0100000001FE\n:040000056000100087\n" ++ eof);
}

test "upper address" {
    var out: [0x10001]u8 = undefined;
    const img = try parse(at_flash ++ ":0100000001FE\n:02000004600199\n:0100000002FD\n" ++ eof, 0x60000000, &out);
    try testing.expectEqual(0x10001, img.len);
    try testing.expectEqual(1, img[0]);
    try testing.expectEqual(0xFF, img[0xFFFF]);
    try testing.expectEqual(2, img[0x10000]);
}

test "range" {
    try expectFail(error.OutOfRange, ":0100000001FE\n" ++ eof); // below base
    try expectFail(error.OutOfRange, at_flash ++ ":0100400001BE\n" ++ eof); // one past the end
    var want: [64]u8 = @splat(0xFF);
    want[63] = 1;
    try expectImage(&want, at_flash ++ ":01003F0001BF\n" ++ eof);
}

test "damaged files" {
    try expectFail(error.CutShort, "");
    try expectFail(error.NoData, eof);
    try expectFail(error.NoColon, at_flash ++ "0100000001FE\n" ++ eof);
    try expectFail(error.BadDigit, at_flash ++ ":01000000G1FE\n" ++ eof);
    try expectFail(error.BadChecksum, at_flash ++ ":0100000001FF\n" ++ eof);
    try expectFail(error.BadLength, at_flash ++ ":0200000001FD\n" ++ eof);
    try expectFail(error.BadLength, at_flash ++ ":0100000001F\n" ++ eof);
    try expectFail(error.BadLength, ":\n" ++ eof);
    try expectFail(error.UnknownRecord, at_flash ++ ":0100000901F5\n" ++ eof);
}

test "cut short anywhere" {
    const good = at_flash ++ ":020000000102FB\n" ++ eof;
    var out: [64]u8 = undefined;
    for (0..good.len - 1) |n| {
        if (parse(good[0..n], 0x60000000, &out)) |_| return error.TestUnexpectedResult else |_| {}
    }
}
