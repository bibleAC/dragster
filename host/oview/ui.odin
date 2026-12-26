package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import sdl "vendor:sdl3"
import ttf "vendor:sdl3/ttf"

MONO_PX :: 15.0
DISPLAY_PX :: 15.0
PAD :: 12.0

FIRST_GLYPH :: ' '
LAST_GLYPH :: '~'
N_GLYPHS :: int(LAST_GLYPH - FIRST_GLYPH) + 1
DEBUG_SCALE :: 1.5

Font :: struct {
	tex:    ^sdl.Texture,
	glyph:  [N_GLYPHS]sdl.FRect,
	height: f32,
}

Font_Kind :: enum {
	Mono,
	Display,
}

fonts: [Font_Kind]Font
ttf_up: bool
char_w: f32 = 8 * DEBUG_SCALE
line_h: f32 = 18

DESK :: sdl.Color{0x17, 0x16, 0x13, 0xff}
SURFACE :: sdl.Color{0x21, 0x1f, 0x1b, 0xff}
SURFACE_LOW :: sdl.Color{0x1b, 0x1a, 0x16, 0xff}
RAISED :: sdl.Color{0x2a, 0x27, 0x22, 0xff}
HOVER :: sdl.Color{0x34, 0x30, 0x2a, 0xff}
LINE :: sdl.Color{0x3a, 0x36, 0x2f, 0xff}
LINE_SOFT :: sdl.Color{0x2f, 0x2c, 0x26, 0xff}
TEXT :: sdl.Color{0xe8, 0xe0, 0xcc, 0xff}
MUTED :: sdl.Color{0x9a, 0x91, 0x7e, 0xff}
FAINT :: sdl.Color{0x6b, 0x64, 0x55, 0xff}
AMBER :: sdl.Color{0xf2, 0xa9, 0x3b, 0xff}
AMBER_LIGHT :: sdl.Color{0xff, 0xc5, 0x6b, 0xff}
ORANGE :: sdl.Color{0xe8, 0x61, 0x2c, 0xff}
TEAL :: sdl.Color{0x5f, 0xa3, 0x9c, 0xff}
GREEN :: sdl.Color{0x8f, 0xd6, 0x9b, 0xff}
RED :: sdl.Color{0xd0, 0x53, 0x3a, 0xff}
BLUE :: sdl.Color{0x6f, 0x9f, 0xc0, 0xff}
CYAN :: sdl.Color{0x8c, 0xcb, 0xe0, 0xff}
BAR :: sdl.Color{0xe6, 0xdf, 0xcd, 0xff}
BAR_TEXT :: sdl.Color{0x2a, 0x26, 0x20, 0xff}
BAR_MUTED :: sdl.Color{0x6b, 0x63, 0x52, 0xff}

@(rodata)
ALGO_COLORS := [?]sdl.Color {
	{0xf2, 0xa9, 0x3b, 0xff},
	{0x8f, 0xd6, 0x9b, 0xff},
	{0x6f, 0x9f, 0xc0, 0xff},
	{0xd2, 0xa8, 0xd6, 0xff},
	{0x7c, 0xc2, 0xba, 0xff},
	{0xd0, 0x53, 0x3a, 0xff},
	{0xff, 0xc5, 0x6b, 0xff},
	{0x8c, 0xcb, 0xe0, 0xff},
}

Image :: struct {
	tex:  ^sdl.Texture,
	xrgb: []u32,
	w, h: int,
}

Detection :: struct {
	res: Line_Result,
	dbg: Line_Debug,
	us:  f64,
}

B_COLOR :: sdl.Color{0xd2, 0xa8, 0xd6, 0xff}

algo_color :: proc(algo: int) -> (c: sdl.Color) {
	return ALGO_COLORS[max(algo, 0) % len(ALGO_COLORS)]
}

fill :: proc(r: ^sdl.Renderer, rc: sdl.FRect, c: sdl.Color) {
	sdl.SetRenderDrawColor(r, c.r, c.g, c.b, c.a)
	rc := rc
	sdl.RenderFillRect(r, &rc)
}

fill_rects :: proc(r: ^sdl.Renderer, rcs: []sdl.FRect, c: sdl.Color) {
	if len(rcs) == 0 {
		return
	}
	sdl.SetRenderDrawColor(r, c.r, c.g, c.b, c.a)
	sdl.RenderFillRects(r, raw_data(rcs), i32(len(rcs)))
}

frame_rect :: proc(r: ^sdl.Renderer, rc: sdl.FRect, c: sdl.Color) {
	sdl.SetRenderDrawColor(r, c.r, c.g, c.b, c.a)
	rc := rc
	sdl.RenderRect(r, &rc)
}

line :: proc(r: ^sdl.Renderer, x0, y0, x1, y1: f32, c: sdl.Color) {
	sdl.SetRenderDrawColor(r, c.r, c.g, c.b, c.a)
	sdl.RenderLine(r, x0, y0, x1, y1)
}

arrow_down :: proc(r: ^sdl.Renderer, cx, cy, w: f32, c: sdl.Color) {
	sdl.SetRenderDrawColor(r, c.r, c.g, c.b, c.a)
	for i: f32 = 0; i < w / 2; i += 1 {
		sdl.RenderLine(r, cx - w / 2 + i, cy - w / 4 + i, cx + w / 2 - i, cy - w / 4 + i)
	}
}

@(private = "file")
find_font :: proc(family: string) -> (path, found: string, ok: bool) {
	desc := os.Process_Desc {
		command = []string{"fc-match", "-f", "%{family[0]}\n%{file}", family},
	}
	state, out, errs, err := os.process_exec(desc, context.temp_allocator)
	if err != nil || state.exit_code != 0 {
		return
	}
	_ = errs
	lines := strings.split_lines(string(out), context.temp_allocator)
	if len(lines) < 2 || len(lines[1]) == 0 {
		return
	}
	return lines[1], lines[0], true
}

@(private = "file")
build_atlas :: proc(r: ^sdl.Renderer, f: ^Font, family: string, px: f32) -> (ok: bool) {
	path, found, have := find_font(family)
	if have == false {
		fmt.eprintfln("ui: no font found for \"%s\" (fc-match failed)", family)
		return false
	}
	if strings.equal_fold(found[:min(6, len(found))], family[:min(6, len(family))]) == false {
		fmt.eprintfln("ui: \"%s\" not installed, using \"%s\"", family, found)
	}

	font := ttf.OpenFont(strings.clone_to_cstring(path, context.temp_allocator), px)
	if font == nil {
		fmt.eprintfln("ui: %s: %s", path, sdl.GetError())
		return false
	}
	defer ttf.CloseFont(font)
	ttf.SetFontHinting(font, .LIGHT)

	glyph: [N_GLYPHS]^sdl.Surface
	defer for g in glyph {
		sdl.DestroySurface(g)
	}
	total_w: i32 = 0
	h := ttf.GetFontHeight(font)
	for i in 0 ..< N_GLYPHS {
		ch := u8(FIRST_GLYPH) + u8(i)
		adv: i32
		if ttf.GetGlyphMetrics(font, u32(ch), nil, nil, nil, nil, &adv) == false {
			adv = h / 2
		}
		if ch != ' ' {
			glyph[i] = ttf.RenderText_Blended(font, ([^]u8)(&ch), 1, {255, 255, 255, 255})
			if glyph[i] == nil {
				return false
			}
		}
		w := glyph[i] != nil ? glyph[i].w : adv
		f.glyph[i] = {f32(total_w), 0, f32(w), f32(h)}
		total_w += w + 1
		if glyph[i] != nil && glyph[i].h > h {
			h = glyph[i].h
		}
	}

	atlas := sdl.CreateSurface(total_w, h, .RGBA32)
	if atlas == nil {
		return false
	}
	defer sdl.DestroySurface(atlas)
	sdl.FillSurfaceRect(atlas, nil, sdl.MapSurfaceRGBA(atlas, 255, 255, 255, 0))
	for g, i in glyph {
		if g == nil {
			continue
		}
		sdl.SetSurfaceBlendMode(g, sdl.BLENDMODE_NONE)
		dst := sdl.Rect{i32(f.glyph[i].x), 0, g.w, g.h}
		sdl.BlitSurface(g, nil, atlas, &dst)
	}
	f.tex = sdl.CreateTextureFromSurface(r, atlas)
	if f.tex == nil {
		fmt.eprintfln("ui: could not build the glyph atlas for %s: %s", family, sdl.GetError())
		return false
	}
	sdl.SetTextureBlendMode(f.tex, sdl.BLENDMODE_BLEND)
	f.height = f32(h)
	return true
}

ui_init :: proc(r: ^sdl.Renderer) {
	if ttf.Init() == false {
		fmt.eprintln("ui: TTF_Init:", sdl.GetError(), "(using the debug font)")
		return
	}
	ttf_up = true
	build_atlas(r, &fonts[.Mono], "MartianMono Nerd Font", MONO_PX)
	build_atlas(r, &fonts[.Display], "Oxanium", DISPLAY_PX)
	if fonts[.Mono].tex != nil {
		char_w = fonts[.Mono].glyph['M' - FIRST_GLYPH].w
		line_h = math.ceil(fonts[.Mono].height) + 2
	}
}

ui_quit :: proc() {
	for &f in fonts {
		if f.tex != nil {
			sdl.DestroyTexture(f.tex)
		}
		f = {}
	}
	if ttf_up {
		ttf.Quit()
	}
	ttf_up = false
}

@(private = "file")
glyph_index :: proc(ch: u8) -> int {
	i := int(ch) - int(FIRST_GLYPH)
	return i >= 0 && i < N_GLYPHS ? i : int('?' - FIRST_GLYPH)
}

@(private = "file")
font_width :: proc(f: ^Font, s: string) -> (w: f32) {
	if f.tex == nil {
		return 8 * DEBUG_SCALE * f32(len(s))
	}
	for i in 0 ..< len(s) {
		w += f.glyph[glyph_index(s[i])].w
	}
	return
}

@(private = "file")
font_draw :: proc(r: ^sdl.Renderer, f: ^Font, x, y: f32, c: sdl.Color, s: string) {
	if f.tex == nil {
		sdl.SetRenderDrawColor(r, c.r, c.g, c.b, c.a)
		sdl.SetRenderScale(r, DEBUG_SCALE, DEBUG_SCALE)
		yy := (y + (line_h - 2 - 8 * DEBUG_SCALE) / 2) / DEBUG_SCALE
		sdl.RenderDebugText(r, x / DEBUG_SCALE, yy, strings.clone_to_cstring(s, context.temp_allocator))
		sdl.SetRenderScale(r, 1, 1)
		return
	}
	sdl.SetTextureColorMod(f.tex, c.r, c.g, c.b)
	sdl.SetTextureAlphaMod(f.tex, c.a)
	yy := math.round(y + (line_h - 2 - f.height) / 2)
	xx := x
	for i in 0 ..< len(s) {
		g := &f.glyph[glyph_index(s[i])]
		if s[i] != ' ' {
			dst := sdl.FRect{math.round(xx), yy, g.w, g.h}
			sdl.RenderTexture(r, f.tex, g, &dst)
		}
		xx += g.w
	}
}

@(private = "file")
title_font :: proc() -> ^Font {
	return fonts[.Display].tex != nil ? &fonts[.Display] : &fonts[.Mono]
}

text :: proc(r: ^sdl.Renderer, x, y: f32, c: sdl.Color, s: string) {
	font_draw(r, &fonts[.Mono], x, y, c, s)
}

text_width :: proc(s: string) -> f32 {
	return font_width(&fonts[.Mono], s)
}

text_right :: proc(r: ^sdl.Renderer, x_right, y: f32, c: sdl.Color, s: string) {
	text(r, x_right - text_width(s), y, c, s)
}

title :: proc(r: ^sdl.Renderer, x, y: f32, c: sdl.Color, s: string) {
	font_draw(r, title_font(), x, y, c, s)
}

title_width :: proc(s: string) -> f32 {
	return font_width(title_font(), s)
}

row_kv :: proc(r: ^sdl.Renderer, x, x_right, y: f32, label: string, vc: sdl.Color, value: string) {
	text(r, x, y, MUTED, label)
	text_right(r, x_right, y, vc, value)
}

heading :: proc(r: ^sdl.Renderer, x, x_right, y: f32, s: string) -> f32 {
	title(r, x, y, AMBER, s)
	lx := x + title_width(s) + 10
	ly := y + line_h / 2
	if lx < x_right {
		line(r, lx, ly, x_right, ly, LINE)
	}
	return y + line_h + 4
}

clip_chars :: proc(s: string, n: int) -> string {
	return s[:clamp(n, 0, len(s))]
}

in_rect :: proc(rc: sdl.FRect, x, y: f32) -> (inside: bool) {
	return x >= rc.x && x < (rc.x + rc.w) && y >= rc.y && y < (rc.y + rc.h)
}

mouse :: proc(r: ^sdl.Renderer) -> (x, y: f32) {
	wx, wy: f32
	_ = sdl.GetMouseState(&wx, &wy)
	sdl.RenderCoordinatesFromWindow(r, wx, wy, &x, &y)
	return
}

fit_rect :: proc(img_w, img_h: int, area: sdl.FRect) -> (dst: sdl.FRect) {
	scale := min(area.w / f32(img_w), area.h / f32(img_h))
	w := f32(img_w) * scale
	h := f32(img_h) * scale
	return {area.x + (area.w - w) / 2, area.y + (area.h - h) / 2, w, h}
}

image_update :: proc(r: ^sdl.Renderer, img: ^Image, gray: []u8, w, h: int) -> (ok: bool) {
	n := w * h
	if len(gray) < n {
		return false
	}

	if img.tex == nil || img.w != w || img.h != h {
		image_destroy(img)
		img.tex = sdl.CreateTexture(r, .XRGB8888, .STREAMING, i32(w), i32(h))
		if img.tex == nil {
			fmt.eprintln("CreateTexture:", sdl.GetError())
			return false
		}
		sdl.SetTextureScaleMode(img.tex, .NEAREST)
		img.xrgb = make(type_of(img.xrgb), n)
		if img.xrgb == nil {
			image_destroy(img)
			return false
		}
		img.w = w
		img.h = h
	}

	for i in 0 ..< n {
		v := u32(gray[i])
		img.xrgb[i] = 0xFF000000 | (v << 16) | (v << 8) | v
	}
	return sdl.UpdateTexture(img.tex, nil, raw_data(img.xrgb), i32(w) * size_of(u32))
}

image_destroy :: proc(img: ^Image) {
	if img.tex != nil {
		sdl.DestroyTexture(img.tex)
	}
	delete(img.xrgb)
	img^ = {}
}

run_detection :: proc(algo: Line_Algo, img: []u8, w, h: int, p: Line_Params, d: ^Detection) {
	p := p
	d^ = {}
	t0 := sdl.GetPerformanceCounter()
	algo.fn(raw_data(img), i32(w), i32(h), &p, &d.res, &d.dbg)
	t1 := sdl.GetPerformanceCounter()
	d.us = f64(t1 - t0) * 1e6 / f64(sdl.GetPerformanceFrequency())
}

@(private = "file")
to_screen :: proc(dst: sdl.FRect, w, h: int, x, y: f32) -> (p: sdl.FPoint) {
	return {dst.x + x * dst.w / f32(w), dst.y + y * dst.h / f32(h)}
}

@(private = "file")
thick_line :: proc(r: ^sdl.Renderer, a, b: sdl.FPoint) {
	for o in -1 ..= 1 {
		sdl.RenderLine(r, a.x + f32(o), a.y, b.x + f32(o), b.y)
	}
}

draw_detection :: proc(
	r: ^sdl.Renderer,
	dst: sdl.FRect,
	w, h: int,
	p: Line_Params,
	res: Line_Result,
	dbg: Line_Debug,
	c: sdl.Color,
	with_points: bool,
) {
	if res.found == false {
		return
	}
	yref := ref_y(p, h)
	xref := 0.5 * f32(w) + res.offset_px
	sdl.SetRenderDrawColor(r, c.r, c.g, c.b, c.a)

	if math.is_nan(res.heading_deg) {
		thick_line(r, to_screen(dst, w, h, xref, yref - 10), to_screen(dst, w, h, xref, yref + 10))
	} else {
		k := math.tan(math.to_radians(res.heading_deg))
		thick_line(
			r,
			to_screen(dst, w, h, xref + yref * k, 0),
			to_screen(dst, w, h, xref + (yref - f32(h)) * k, f32(h)),
		)
	}

	if with_points {
		sz := max(4, 1.5 * dst.w / f32(w))
		for i in 0 ..< dbg.n {
			pt := to_screen(dst, w, h, dbg.x[i], dbg.y[i])
			fill(r, {pt.x - sz / 2, pt.y - sz / 2, sz, sz}, AMBER_LIGHT)
		}
	}
}

draw_ref_row :: proc(r: ^sdl.Renderer, dst: sdl.FRect, w, h: int, p: Line_Params) {
	left := to_screen(dst, w, h, 0, ref_y(p, h))
	right := to_screen(dst, w, h, f32(w), ref_y(p, h))
	fill(r, {left.x, left.y - 1, 24, 3}, CYAN)
	fill(r, {right.x - 24, right.y - 1, 24, 3}, CYAN)
}
