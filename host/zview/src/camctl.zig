const std = @import("std");
const rl = @import("raylib");
const ui = @import("ui.zig");
const input = @import("input.zig");
const fmt = @import("fmt.zig");
const tune = @import("tune.zig");
const log = std.log.scoped(.camera);

const reg = struct {
    const gain = 0x00;
    const aech = 0x08;
    const com3 = 0x0C;
    const aec = 0x10;
    const com8 = 0x13;
    const aew = 0x24;
    const aeb = 0x25;
    const bright = 0x9B;
    const cntrst = 0x9C;
    const sde = 0xA6;
    const sign = 0xAB;
};
const com3_vflip = 0x80;
const com3_mirror = 0x40;
const com8_aec_en = 0x01;
const com8_agc_en = 0x04;
const sde_contrast_bright = 0x04;
const sign_bright_neg = 0x08;
const ae_band = 8;

const Polled = struct { addr: u8, name: []const u8, reset: u8 };
const polled = [_]Polled{
    .{ .addr = reg.com8, .name = "COM8", .reset = 0xCF },
    .{ .addr = reg.gain, .name = "GAIN", .reset = 0x00 },
    .{ .addr = reg.aech, .name = "AECH", .reset = 0x00 },
    .{ .addr = reg.aec, .name = "AEC", .reset = 0x40 },
    .{ .addr = reg.aew, .name = "AEW", .reset = 0x75 },
    .{ .addr = reg.aeb, .name = "AEB", .reset = 0x63 },
    .{ .addr = reg.bright, .name = "BRIGHT", .reset = 0x00 },
    .{ .addr = reg.cntrst, .name = "CNTRST", .reset = 0x20 },
    .{ .addr = reg.sde, .name = "SDE", .reset = 0x06 },
    .{ .addr = reg.sign, .name = "SIGN", .reset = 0x06 },
    .{ .addr = reg.com3, .name = "COM3", .reset = 0x10 },
};
pub const poll_regs = blk: {
    var addrs: [polled.len]u8 = undefined;
    for (polled, &addrs) |p, *a| a.* = p.addr;
    break :blk addrs;
};

pub const Ctl = enum { aec, exposure, agc, gain, target, bright, contrast, flip, mirror };
const n_ctl = @typeInfo(Ctl).@"enum".field_names.len;

const Def = struct { name: []const u8, toggle: bool, min: i32, max: i32, step: i32, def: i32 };

const defs = [n_ctl]Def{
    .{ .name = "auto exposure", .toggle = true, .min = 0, .max = 1, .step = 1, .def = 1 },
    .{ .name = "exposure", .toggle = false, .min = 0, .max = 1023, .step = 4, .def = 64 },
    .{ .name = "auto gain", .toggle = true, .min = 0, .max = 1, .step = 1, .def = 1 },
    .{ .name = "gain", .toggle = false, .min = 0, .max = 255, .step = 1, .def = 0 },
    .{ .name = "ae target", .toggle = false, .min = 16, .max = 240, .step = 2, .def = 108 },
    .{ .name = "brightness", .toggle = false, .min = -255, .max = 255, .step = 2, .def = 0 },
    .{ .name = "contrast", .toggle = false, .min = 0, .max = 255, .step = 1, .def = 32 },
    .{ .name = "flip (vert)", .toggle = true, .min = 0, .max = 1, .step = 1, .def = 0 },
    .{ .name = "mirror (horiz)", .toggle = true, .min = 0, .max = 1, .step = 1, .def = 0 },
};

pub const max_ops = 32;
pub const Op = struct { reg: u8, val: u8 };

pub const Cam = struct {
    reg: [256]u8 = @splat(0),
    have: [256]bool = @splat(false),
    ops: [max_ops]Op = undefined,
    n_ops: usize = 0,
    sel: usize = 0,
    drag: ?usize = null,
    drag_x: f32 = 0,
    drag_w: f32 = 1,
    row: [n_ctl]ui.Rect = undefined,
    track: [n_ctl]ui.Rect = undefined,
    drawn: bool = false,

    pub fn ready(cm: *const Cam) bool {
        for (poll_regs) |r| if (cm.have[r] == false) return false;
        return true;
    }

    fn get(cm: *const Cam, k: Ctl) i32 {
        const r = &cm.reg;
        return switch (k) {
            .aec => @intFromBool(r[reg.com8] & com8_aec_en != 0),
            .exposure => (@as(i32, r[reg.aech]) << 8) | r[reg.aec],
            .agc => @intFromBool(r[reg.com8] & com8_agc_en != 0),
            .gain => r[reg.gain],
            .target => (@as(i32, r[reg.aew]) + r[reg.aeb]) >> 1,
            .bright => if (r[reg.sign] & sign_bright_neg != 0) -@as(i32, r[reg.bright]) else r[reg.bright],
            .contrast => r[reg.cntrst],
            .flip => @intFromBool(r[reg.com3] & com3_vflip != 0),
            .mirror => @intFromBool(r[reg.com3] & com3_mirror != 0),
        };
    }

    fn put(cm: *Cam, addr: u8, val: u8) void {
        if (cm.have[addr] and cm.reg[addr] == val) return;
        cm.reg[addr] = val;
        for (cm.ops[0..cm.n_ops]) |*o| {
            if (o.reg == addr) {
                o.val = val;
                return;
            }
        }
        if (cm.n_ops < max_ops) {
            cm.ops[cm.n_ops] = .{ .reg = addr, .val = val };
            cm.n_ops += 1;
        }
    }

    fn bit(v: u8, mask: u8, on: bool) u8 {
        return if (on) v | mask else v & ~mask;
    }

    fn set(cm: *Cam, k: Ctl, v_in: i32) void {
        const d = defs[@backingInt(k)];
        const v = std.math.clamp(v_in, d.min, d.max);
        const r = &cm.reg;
        switch (k) {
            .aec => cm.put(reg.com8, bit(r[reg.com8], com8_aec_en, v != 0)),
            .exposure => {
                cm.put(reg.com8, bit(r[reg.com8], com8_aec_en, false));
                cm.put(reg.aech, @intCast(v >> 8));
                cm.put(reg.aec, @truncate(@as(u32, @intCast(v))));
            },
            .agc => cm.put(reg.com8, bit(r[reg.com8], com8_agc_en, v != 0)),
            .gain => {
                cm.put(reg.com8, bit(r[reg.com8], com8_agc_en, false));
                cm.put(reg.gain, @intCast(v));
            },
            .target => {
                cm.put(reg.aew, @intCast(@min(255, v + ae_band)));
                cm.put(reg.aeb, @intCast(@max(0, v - ae_band)));
            },
            .bright => {
                cm.put(reg.sde, r[reg.sde] | sde_contrast_bright);
                cm.put(reg.sign, bit(r[reg.sign], sign_bright_neg, v < 0));
                cm.put(reg.bright, @intCast(@abs(v)));
            },
            .contrast => {
                cm.put(reg.sde, r[reg.sde] | sde_contrast_bright);
                cm.put(reg.cntrst, @intCast(v));
            },
            .flip => cm.put(reg.com3, bit(r[reg.com3], com3_vflip, v != 0)),
            .mirror => cm.put(reg.com3, bit(r[reg.com3], com3_mirror, v != 0)),
        }
    }

    fn reset(cm: *Cam, k: Ctl) void {
        switch (k) {
            .exposure => cm.set(.aec, 1),
            .gain => cm.set(.agc, 1),
            else => cm.set(k, defs[@backingInt(k)].def),
        }
    }

    fn isAuto(cm: *const Cam, k: Ctl) bool {
        return (k == .exposure and cm.get(.aec) != 0) or (k == .gain and cm.get(.agc) != 0);
    }

    fn format(cm: *const Cam, k: Ctl, buf: []u8) []const u8 {
        const v = cm.get(k);
        const a = if (cm.isAuto(k)) "a " else "";
        return switch (k) {
            .aec, .agc, .flip, .mirror => if (v != 0) "on" else "off",
            .gain => fmt.str(buf, "{s}{d:.2}x", .{ a, gainX(v) }),
            .contrast => fmt.str(buf, "{d:.2}x", .{@as(f32, @floatFromInt(v)) / 32.0}),
            .exposure => fmt.str(buf, "{s}{d}", .{ a, v }),
            .bright => fmt.str(buf, "{s}{d}", .{ if (v >= 0) "+" else "-", @abs(v) }),
            else => fmt.str(buf, "{d}", .{v}),
        };
    }

    fn rowAt(cm: *const Cam, x: f32, y: f32) ?usize {
        if (cm.drawn == false) return null;
        for (0..n_ctl) |k| if (ui.inRect(cm.row[k], x, y)) return k;
        return null;
    }

    fn step(cm: *Cam, k: Ctl, dir: i32, mult: i32) void {
        const d = defs[@backingInt(k)];
        cm.set(k, if (d.toggle) @intFromBool(dir > 0) else cm.get(k) + dir * mult * d.step);
    }

    pub fn event(cm: *Cam, e: input.Event, keys: bool) bool {
        if (e == .up and e.up.button == .left) cm.drag = null;
        if (cm.ready() == false) return false;
        switch (e) {
            .down => |b| {
                const k = cm.rowAt(b.x, b.y) orelse return false;
                const ctl: Ctl = @fromBackingInt(@intCast(k));
                cm.sel = k;
                if (b.button == .right) {
                    cm.reset(ctl);
                    return true;
                }
                if (b.button != .left) return true;
                if (defs[k].toggle) {
                    cm.set(ctl, @intFromBool(cm.get(ctl) == 0));
                    return true;
                }
                if (ui.inRect(cm.track[k], b.x, b.y)) {
                    cm.drag = k;
                    cm.drag_x = cm.track[k].x + 8;
                    cm.drag_w = cm.track[k].width - 16;
                    cm.set(ctl, valueAt(k, cm.drag_x, cm.drag_w, b.x));
                }
                return true;
            },
            .motion => |m| {
                const k = cm.drag orelse return false;
                cm.set(@fromBackingInt(@intCast(k)), valueAt(k, cm.drag_x, cm.drag_w, m.x));
                return true;
            },
            .wheel => |w| {
                const m = ui.mouse();
                const k = cm.rowAt(m.x, m.y) orelse return false;
                cm.sel = k;
                cm.step(@fromBackingInt(@intCast(k)), if (w > 0) 1 else -1, if (input.shiftDown()) 10 else 1);
                return true;
            },
            .char => |ch| {
                if (keys == false) return false;
                const s = input.charStep(ch);
                const ctl: Ctl = @fromBackingInt(@intCast(cm.sel));
                switch (s.step) {
                    .none => return false,
                    .minus => cm.step(ctl, -1, @intFromFloat(s.mult)),
                    .plus => cm.step(ctl, 1, @intFromFloat(s.mult)),
                }
                return true;
            },
            .key => |k| {
                if (keys == false) return false;
                if (k.key == rl.KEY_UP) {
                    cm.sel = (cm.sel + n_ctl - 1) % n_ctl;
                    return true;
                }
                if (k.key == rl.KEY_DOWN) {
                    cm.sel = (cm.sel + 1) % n_ctl;
                    return true;
                }
                if (k.key == rl.KEY_BACKSPACE) {
                    cm.reset(@fromBackingInt(@intCast(cm.sel)));
                    return true;
                }
                return false;
            },
            else => return false,
        }
    }

    pub fn draw(cm: *Cam, x: f32, x_right: f32, y0: f32) f32 {
        var y = y0;
        cm.drawn = false;
        if (cm.ready() == false) {
            ui.text(x, y, ui.faint, "reading the camera ...");
            return y + ui.line_h;
        }
        const track_x = x + ui.char_w * 15 + 6;
        const track_r = x_right - ui.char_w * 8 - 10;
        var val: [32]u8 = undefined;
        for (0..n_ctl) |k| {
            const d = defs[k];
            const ctl: Ctl = @fromBackingInt(@intCast(k));
            const row = ui.rect(x - 6, y - 3, x_right - x + 12, ui.line_h);
            cm.row[k] = row;
            if (k == cm.sel) {
                ui.fillRect(row, ui.hover);
                ui.fillXywh(row.x, row.y, 3, row.height, ui.amber);
            }
            const v = cm.get(ctl);
            const autom = cm.isAuto(ctl);
            const tc = if (autom) ui.muted else ui.text_col;
            ui.text(x, y, tc, d.name);
            const is_switch = ctl == .aec or ctl == .agc;
            const vc = if (d.toggle == false) tc else if (is_switch == false) ui.text_col else if (v != 0) ui.green else ui.amber;
            ui.textRight(x_right, y, vc, cm.format(ctl, &val));
            const t = ui.rect(track_x, row.y, track_r - track_x, row.height);
            cm.track[k] = ui.rect(t.x - 8, t.y, t.width + 16, t.height);
            const cy = t.y + t.height / 2;
            if (d.toggle) {
                const sw = ui.rect(t.x, cy - 6, 30, 12);
                ui.fillRect(sw, if (v != 0) ui.teal else ui.line_col);
                ui.fillXywh(if (v != 0) sw.x + sw.width - 12 else sw.x, sw.y, 12, 12, ui.text_col);
            } else {
                const span: f32 = @floatFromInt(d.max - d.min);
                const f = std.math.clamp(@as(f32, @floatFromInt(v - d.min)) / span, 0, 1);
                const df = @as(f32, @floatFromInt(d.def - d.min)) / span;
                const hx = t.x + t.width * f;
                ui.fillXywh(t.x, cy - 2, t.width, 4, ui.line_col);
                ui.fillXywh(t.x, cy - 2, hx - t.x, 4, if (autom) ui.faint else ui.teal);
                if (autom == false or ctl == .target) ui.fillXywh(t.x + t.width * df - 1, cy - 6, 2, 12, ui.muted);
                ui.fillXywh(hx - 3, cy - 7, 6, 14, if (cm.drag == k) ui.amber_light else if (autom) ui.muted else ui.text_col);
            }
            y += ui.line_h;
        }
        cm.drawn = true;
        return y;
    }

    pub fn save(cm: *const Cam, io: std.Io) !void {
        if (cm.ready() == false) return error.NoCamera;
        try tune.ensureDir(io, "params");
        var out: [1024]u8 = undefined;
        var w: std.Io.Writer = .fixed(&out);
        try w.writeAll("# OV7725 registers set in the viewer: reg value (hex)\n");
        for (poll_regs) |r| try w.print("0x{X:0>2} 0x{X:0>2}\n", .{ r, cm.reg[r] });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "params/camera.txt", .data = w.buffered() });
        log.info("saved params/camera.txt; for the table in ov7725_init() (changes from reset only):", .{});

        var sbuf: [1024]u8 = undefined;
        var so = std.Io.File.stdout().writer(io, &sbuf);
        const o = &so.interface;
        var shown: usize = 0;
        for (polled) |p| {
            const r = p.addr;
            const v = cm.reg[r];
            if ((r == reg.aech or r == reg.aec) and cm.reg[reg.com8] & com8_aec_en != 0) continue;
            if (r == reg.gain and cm.reg[reg.com8] & com8_agc_en != 0) continue;
            if (v == p.reset) continue;
            var nb: [32]u8 = undefined;
            try o.print("    {{ {s:<20} 0x{X:0>2} }},\n", .{ fmt.str(&nb, "OV7725_REG_{s},", .{p.name}), v });
            shown += 1;
        }
        if (shown == 0) try o.writeAll("    (nothing: all at their reset values)\n");
        try o.flush();
    }
};

fn valueAt(k: usize, track_x: f32, track_w: f32, mx: f32) i32 {
    const f = std.math.clamp((mx - track_x) / track_w, 0, 1);
    return defs[k].min + @as(i32, @intFromFloat(@round(f * @as(f32, @floatFromInt(defs[k].max - defs[k].min)))));
}

fn gainX(g: i32) f32 {
    var x: f32 = 1.0 + @as(f32, @floatFromInt(g & 15)) / 16.0;
    var b: u5 = 4;
    while (b < 8) : (b += 1) {
        if (g & (@as(i32, 1) << b) != 0) x *= 2;
    }
    return x;
}
