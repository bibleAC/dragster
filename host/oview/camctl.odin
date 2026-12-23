package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import sdl "vendor:sdl3"

Cam_Ctl :: enum {
	Aec,
	Exposure,
	Agc,
	Gain,
	Target,
	Bright,
	Contrast,
	Flip,
	Mirror,
}

CAM_MAX_OPS :: 32

R_GAIN :: 0x00
R_AECH :: 0x08
R_COM3 :: 0x0C
R_AEC :: 0x10
R_COM8 :: 0x13
R_AEW :: 0x24
R_AEB :: 0x25
R_BRIGHT :: 0x9B
R_CNTRST :: 0x9C
R_SDE :: 0xA6
R_SIGN :: 0xAB

COM3_VFLIP :: 0x80
COM3_MIRROR :: 0x40
COM8_AEC_EN :: 0x01
COM8_AGC_EN :: 0x04
SDE_CONTRAST_BRIGHT :: 0x04
SIGN_BRIGHT_NEG :: 0x08
AE_BAND :: 8

@(rodata)
CAM_POLL_REGS := [?]u8{R_COM8, R_GAIN, R_AECH, R_AEC, R_AEW, R_AEB, R_BRIGHT, R_CNTRST, R_SDE, R_SIGN, R_COM3}

Cam_Op :: struct {
	reg, val: u8,
}

Cam_Def :: struct {
	name:                 string,
	toggle:               bool,
	min, max, step, def_: int,
}

@(rodata)
CAM_DEFS := [Cam_Ctl]Cam_Def {
	.Aec      = {"auto exposure", true, 0, 1, 1, 1},
	.Exposure = {"exposure", false, 0, 1023, 4, 64},
	.Agc      = {"auto gain", true, 0, 1, 1, 1},
	.Gain     = {"gain", false, 0, 255, 1, 0},
	.Target   = {"ae target", false, 16, 240, 2, 108},
	.Bright   = {"brightness", false, -255, 255, 2, 0},
	.Contrast = {"contrast", false, 0, 255, 1, 32},
	.Flip     = {"flip (vert)", true, 0, 1, 1, 0},
	.Mirror   = {"mirror (horiz)", true, 0, 1, 1, 0},
}

Cam :: struct {
	reg:    [256]u8,
	have:   [256]bool,
	ops:    [CAM_MAX_OPS]Cam_Op,
	n_ops:  int,
	sel:    Cam_Ctl,
	drag:   Maybe(Cam_Ctl),
	drag_x: f32,
	drag_w: f32,
	row:    [Cam_Ctl]sdl.FRect,
	track:  [Cam_Ctl]sdl.FRect,
	drawn:  bool,
}

cam_init :: proc(c: ^Cam) {
	c^ = {}
}

cam_ready :: proc(c: ^Cam) -> bool {
	for reg in CAM_POLL_REGS {
		if c.have[reg] == false {
			return false
		}
	}
	return true
}

@(private = "file")
get :: proc(c: ^Cam, k: Cam_Ctl) -> int {
	r := &c.reg
	switch k {
	case .Aec:
		return r[R_COM8] & COM8_AEC_EN != 0 ? 1 : 0
	case .Exposure:
		return int(r[R_AECH]) << 8 | int(r[R_AEC])
	case .Agc:
		return r[R_COM8] & COM8_AGC_EN != 0 ? 1 : 0
	case .Gain:
		return int(r[R_GAIN])
	case .Target:
		return (int(r[R_AEW]) + int(r[R_AEB])) / 2
	case .Bright:
		return r[R_SIGN] & SIGN_BRIGHT_NEG != 0 ? -int(r[R_BRIGHT]) : int(r[R_BRIGHT])
	case .Contrast:
		return int(r[R_CNTRST])
	case .Flip:
		return r[R_COM3] & COM3_VFLIP != 0 ? 1 : 0
	case .Mirror:
		return r[R_COM3] & COM3_MIRROR != 0 ? 1 : 0
	}
	return 0
}

@(private = "file")
put :: proc(c: ^Cam, reg, val: u8) {
	if c.have[reg] && c.reg[reg] == val {
		return
	}
	c.reg[reg] = val
	for i in 0 ..< c.n_ops {
		if c.ops[i].reg == reg {
			c.ops[i].val = val
			return
		}
	}
	if c.n_ops < CAM_MAX_OPS {
		c.ops[c.n_ops] = {reg, val}
		c.n_ops += 1
	}
}

@(private = "file")
with_bit :: proc(v: u8, bit: u8, on: bool) -> u8 {
	return on ? v | bit : v & ~bit
}

@(private = "file")
set :: proc(c: ^Cam, k: Cam_Ctl, value: int) {
	d := CAM_DEFS[k]
	v := clamp(value, d.min, d.max)
	r := &c.reg
	switch k {
	case .Aec:
		put(c, R_COM8, with_bit(r[R_COM8], COM8_AEC_EN, v != 0))
	case .Exposure:
		put(c, R_COM8, with_bit(r[R_COM8], COM8_AEC_EN, false))
		put(c, R_AECH, u8(v >> 8))
		put(c, R_AEC, u8(v & 0xFF))
	case .Agc:
		put(c, R_COM8, with_bit(r[R_COM8], COM8_AGC_EN, v != 0))
	case .Gain:
		put(c, R_COM8, with_bit(r[R_COM8], COM8_AGC_EN, false))
		put(c, R_GAIN, u8(v))
	case .Target:
		put(c, R_AEW, u8(min(255, v + AE_BAND)))
		put(c, R_AEB, u8(max(0, v - AE_BAND)))
	case .Bright:
		put(c, R_SDE, r[R_SDE] | SDE_CONTRAST_BRIGHT)
		put(c, R_SIGN, with_bit(r[R_SIGN], SIGN_BRIGHT_NEG, v < 0))
		put(c, R_BRIGHT, u8(abs(v)))
	case .Contrast:
		put(c, R_SDE, r[R_SDE] | SDE_CONTRAST_BRIGHT)
		put(c, R_CNTRST, u8(v))
	case .Flip:
		put(c, R_COM3, with_bit(r[R_COM3], COM3_VFLIP, v != 0))
	case .Mirror:
		put(c, R_COM3, with_bit(r[R_COM3], COM3_MIRROR, v != 0))
	}
}

@(private = "file")
reset :: proc(c: ^Cam, k: Cam_Ctl) {
	#partial switch k {
	case .Exposure:
		set(c, .Aec, 1)
	case .Gain:
		set(c, .Agc, 1)
	case:
		set(c, k, CAM_DEFS[k].def_)
	}
}

@(private = "file")
gain_x :: proc(g: int) -> f32 {
	x := 1 + f32(g & 15) / 16
	for b in 4 ..< 8 {
		if g & (1 << uint(b)) != 0 {
			x *= 2
		}
	}
	return x
}

@(private = "file")
is_auto :: proc(c: ^Cam, k: Cam_Ctl) -> bool {
	return (k == .Exposure && get(c, .Aec) != 0) || (k == .Gain && get(c, .Agc) != 0)
}

@(private = "file")
format_ctl :: proc(c: ^Cam, k: Cam_Ctl) -> string {
	v := get(c, k)
	a := is_auto(c, k) ? "a " : ""
	switch k {
	case .Aec, .Agc, .Flip, .Mirror:
		return v != 0 ? "on" : "off"
	case .Gain:
		return fmt.tprintf("%s%.2fx", a, gain_x(v))
	case .Contrast:
		return fmt.tprintf("%.2fx", f64(v) / 32)
	case .Exposure:
		return fmt.tprintf("%s%d", a, v)
	case .Bright:
		return fmt.tprintf("%+d", v)
	case .Target:
	}
	return fmt.tprintf("%d", v)
}

@(private = "file")
row_at :: proc(c: ^Cam, x, y: f32) -> (k: Cam_Ctl, ok: bool) {
	if c.drawn == false {
		return
	}
	for rc, kk in c.row {
		if in_rect(rc, x, y) {
			return kk, true
		}
	}
	return
}

@(private = "file")
cam_value_at :: proc(k: Cam_Ctl, track_x, track_w, mx: f32) -> int {
	f := clamp((mx - track_x) / track_w, 0, 1)
	d := CAM_DEFS[k]
	return d.min + int(math.round(f * f32(d.max - d.min)))
}

@(private = "file")
nudge :: proc(c: ^Cam, k: Cam_Ctl, dir, mult: int) {
	d := CAM_DEFS[k]
	if d.toggle {
		set(c, k, dir > 0 ? 1 : 0)
	} else {
		set(c, k, get(c, k) + dir * mult * d.step)
	}
}

cam_event :: proc(c: ^Cam, r: ^sdl.Renderer, e: ^sdl.Event, keys: bool) -> bool {
	if e.type == .MOUSE_BUTTON_UP && e.button.button == sdl.BUTTON_LEFT {
		c.drag = nil
	}
	if cam_ready(c) == false {
		return false
	}
	#partial switch e.type {
	case .MOUSE_BUTTON_DOWN:
		k, ok := row_at(c, e.button.x, e.button.y)
		if ok == false {
			return false
		}
		c.sel = k
		if e.button.button == sdl.BUTTON_RIGHT {
			reset(c, k)
			return true
		}
		if e.button.button != sdl.BUTTON_LEFT {
			return true
		}
		if CAM_DEFS[k].toggle {
			set(c, k, get(c, k) != 0 ? 0 : 1)
			return true
		}
		if in_rect(c.track[k], e.button.x, e.button.y) {
			c.drag = k
			c.drag_x = c.track[k].x + 8
			c.drag_w = c.track[k].w - 16
			set(c, k, cam_value_at(k, c.drag_x, c.drag_w, e.button.x))
		}
		return true
	case .MOUSE_MOTION:
		k, dragging := c.drag.?
		if dragging == false {
			return false
		}
		set(c, k, cam_value_at(k, c.drag_x, c.drag_w, e.motion.x))
		return true
	case .MOUSE_WHEEL:
		mx, my := mouse(r)
		k, ok := row_at(c, mx, my)
		if ok == false || e.wheel.y == 0 {
			return false
		}
		c.sel = k
		mult := sdl.GetModState() & sdl.KMOD_SHIFT != {} ? 10 : 1
		nudge(c, k, e.wheel.y > 0 ? 1 : -1, mult)
		return true
	case .KEY_DOWN:
		if keys == false {
			return false
		}
		mult := e.key.mod & sdl.KMOD_SHIFT != {} ? 10 : 1
		n := len(Cam_Ctl)
		switch e.key.key {
		case sdl.K_UP:
			c.sel = Cam_Ctl((int(c.sel) + n - 1) % n)
			return true
		case sdl.K_DOWN:
			c.sel = Cam_Ctl((int(c.sel) + 1) % n)
			return true
		case sdl.K_EQUALS, sdl.K_PLUS, sdl.K_KP_PLUS:
			nudge(c, c.sel, 1, mult)
			return true
		case sdl.K_MINUS, sdl.K_KP_MINUS:
			nudge(c, c.sel, -1, mult)
			return true
		case sdl.K_BACKSPACE:
			reset(c, c.sel)
			return true
		}
	}
	return false
}

cam_draw :: proc(c: ^Cam, r: ^sdl.Renderer, x, x_right, y: f32) -> f32 {
	c.drawn = false
	if cam_ready(c) == false {
		text(r, x, y, FAINT, "reading the camera ...")
		return y + line_h
	}
	track_x := x + char_w * 15 + 6
	track_r := x_right - char_w * 8 - 10
	yy := y
	for d, k in CAM_DEFS {
		row := sdl.FRect{x - 6, yy - 3, x_right - x + 12, line_h}
		c.row[k] = row
		if k == c.sel {
			fill(r, row, HOVER)
			fill(r, {row.x, row.y, 3, row.h}, AMBER)
		}
		v := get(c, k)
		autom := is_auto(c, k)
		tc := autom ? MUTED : TEXT
		text(r, x, yy, tc, d.name)
		vc := tc
		if d.toggle {
			vc = TEXT
			if k == .Aec || k == .Agc {
				vc = v != 0 ? GREEN : AMBER
			}
		}
		text_right(r, x_right, yy, vc, format_ctl(c, k))

		t := sdl.FRect{track_x, row.y, track_r - track_x, row.h}
		c.track[k] = {t.x - 8, t.y, t.w + 16, t.h}
		cy := t.y + t.h / 2
		if d.toggle {
			sw := sdl.FRect{t.x, cy - 6, 30, 12}
			fill(r, sw, v != 0 ? TEAL : LINE)
			fill(r, {v != 0 ? sw.x + sw.w - 12 : sw.x, sw.y, 12, 12}, TEXT)
		} else {
			f := f32(v - d.min) / f32(d.max - d.min)
			df := f32(d.def_ - d.min) / f32(d.max - d.min)
			hx := t.x + t.w * clamp(f, 0, 1)
			fill(r, {t.x, cy - 2, t.w, 4}, LINE)
			fill(r, {t.x, cy - 2, hx - t.x, 4}, autom ? FAINT : TEAL)
			if autom == false || k == .Target {
				fill(r, {t.x + t.w * df - 1, cy - 6, 2, 12}, MUTED)
			}
			drag, dragging := c.drag.?
			hc := dragging && drag == k ? AMBER_LIGHT : autom ? MUTED : TEXT
			fill(r, {hx - 3, cy - 7, 6, 14}, hc)
		}
		yy += line_h
	}
	c.drawn = true
	return yy
}

cam_save :: proc(c: ^Cam) -> bool {
	if cam_ready(c) == false {
		return false
	}
	if ensure_dir("params") == false {
		return false
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "# OV7725 registers set in the viewer: reg value (hex)\n")
	for reg in CAM_POLL_REGS {
		fmt.sbprintf(&b, "0x%02X 0x%02X\n", reg, c.reg[reg])
	}
	err := os.write_entire_file("params/camera.txt", b.buf[:])
	if err != nil {
		fmt.eprintln("params/camera.txt", err)
	}

	names := [?]string{"COM8", "GAIN", "AECH", "AEC", "AEW", "AEB", "BRIGHT", "CNTRST", "SDE", "SIGN", "COM3"}
	reset_val := [?]u8{0xCF, 0x00, 0x00, 0x40, 0x75, 0x63, 0x00, 0x20, 0x06, 0x06, 0x10}
	fmt.println("saved params/camera.txt; for the table in ov7725_init() (changes from reset only):")
	n := 0
	for reg, i in CAM_POLL_REGS {
		v := c.reg[reg]
		if (reg == R_AECH || reg == R_AEC) && c.reg[R_COM8] & COM8_AEC_EN != 0 {
			continue
		}
		if reg == R_GAIN && c.reg[R_COM8] & COM8_AGC_EN != 0 {
			continue
		}
		if v == reset_val[i] {
			continue
		}
		fmt.printfln("    {{ OV7725_REG_%s,%s0x%02X },", names[i], strings.repeat(" ", 8 - len(names[i]), context.temp_allocator), v)
		n += 1
	}
	if n == 0 {
		fmt.println("    (nothing: all at their reset values)")
	}
	return err == nil
}
