package main

import "core:fmt"
import "core:math"
import sdl "vendor:sdl3"

Series_Kind :: enum {
	Fixed,
	Channel,
	Csv,
	Pc,
}

Fixed_Series :: enum {
	Offset,
	Heading,
	Confidence,
	Loop,
	Detect,
}

PC_OFFSET :: 0
PC_DIFF :: 1

Series :: struct {
	name:  string,
	color: sdl.Color,
	kind:  Series_Kind,
	index: int,
}

make_series :: proc(src: ^Source) -> [dynamic]Series {
	fixed_name := [Fixed_Series]string {
		.Offset     = "offset px",
		.Heading    = "heading deg",
		.Confidence = "confidence",
		.Loop       = "loop ms",
		.Detect     = "detect us",
	}
	fixed_col := [Fixed_Series]sdl.Color {
		.Offset     = ORANGE,
		.Heading    = AMBER,
		.Confidence = MUTED,
		.Loop       = RED,
		.Detect     = MUTED,
	}
	col := [?]sdl.Color{TEAL, GREEN, BLUE, AMBER_LIGHT, CYAN, ALGO_COLORS[4], ALGO_COLORS[5]}
	s: [dynamic]Series
	c_i := 0

	if src.csv_only == false {
		for k in Fixed_Series {
			append(&s, Series{name = fixed_name[k], color = fixed_col[k], kind = .Fixed, index = int(k)})
			if k == .Offset && src.live == false {
				append(&s, Series{name = "pc - robot px", color = TEAL, kind = .Pc, index = PC_DIFF})
			}
		}
		for ci in 0 ..< int(src.h.channel_count) {
			append(&s, Series{name = cstr(src.h.channel[ci][:]), color = col[c_i % len(col)], kind = .Channel, index = ci})
			c_i += 1
		}
	}
	for ci in 0 ..< src.csv.cols {
		if ci == src.csv.key_col {
			continue
		}
		numeric := false
		for r in 0 ..< src.csv.rows {
			if math.is_nan(csv_get(&src.csv, r, ci)) == false {
				numeric = true
				break
			}
		}
		if numeric == false {
			continue
		}
		append(&s, Series{name = src.csv.name[ci], color = col[c_i % len(col)], kind = .Csv, index = ci})
		c_i += 1
	}
	return s
}

series_value :: proc(src: ^Source, rr: ^Rerun, i: int, se: ^Series) -> f32 {
	switch se.kind {
	case .Csv:
		return source_csv_value(src, i, se.index)
	case .Pc:
		if rr == nil {
			return math.nan_f32()
		}
		if se.index == PC_DIFF {
			return rerun_diff(rr, src, i)
		}
		return rr.algo >= 0 && i < rr.n ? rr.off[i] : math.nan_f32()
	case .Channel:
		return source_rec(src, i).channel[se.index]
	case .Fixed:
	}
	r := source_rec(src, i)
	found := .Found in r.flags
	switch Fixed_Series(se.index) {
	case .Offset:
		return found ? r.offset_px : math.nan_f32()
	case .Heading:
		return found ? r.heading_deg : math.nan_f32()
	case .Confidence:
		return found ? r.confidence : 0
	case .Loop:
		return r.loop_us != 0 ? f32(r.loop_us) / 1000 : math.nan_f32()
	case .Detect:
	}
	return r.detect_us != 0 ? f32(r.detect_us) : math.nan_f32()
}

format_value :: proc(v: f32) -> string {
	switch {
	case math.is_nan(v):
		return "-"
	case abs(v) >= 1e5:
		return fmt.tprintf("%.3g", v)
	case abs(v) >= 100:
		return fmt.tprintf("%.0f", v)
	case abs(v) >= 10:
		return fmt.tprintf("%.1f", v)
	}
	return fmt.tprintf("%.2f", v)
}

format_result :: proc(r: Line_Result) -> string {
	hd := math.is_nan(r.heading_deg) ? "-" : fmt.tprintf("%+.1f", r.heading_deg)
	return fmt.tprintf("%+.1f px  %s deg  %.2f", r.offset_px, hd, r.confidence)
}

Samples :: struct {
	src:   ^Source,
	rr:    ^Rerun,
	se:    ^Series,
	rows:  bool,
	shift: f32,
}

samples_of :: proc(src: ^Source, rr: ^Rerun, se: ^Series) -> Samples {
	return {src, rr, se, se.kind == .Csv && src.csv_timed, 0}
}

@(private = "file")
smp_count :: proc(s: ^Samples) -> int {
	return s.rows ? s.src.csv.rows : source_count(s.src)
}

@(private = "file")
smp_t :: proc(s: ^Samples, i: int) -> f32 {
	return (s.rows ? s.src.csv_t_ms[i] : source_t_ms(s.src, i)) + s.shift
}

@(private = "file")
smp_v :: proc(s: ^Samples, i: int) -> f32 {
	return s.rows ? csv_get(&s.src.csv, i, s.se.index) : series_value(s.src, s.rr, i, s.se)
}

@(private = "file")
smp_first :: proc(s: ^Samples, t: f32) -> int {
	tt := t - s.shift
	if s.rows == false {
		return source_index_at(s.src, tt)
	}
	return max(source_csv_row_at(s.src, tt), 0)
}

value_at :: proc(src: ^Source, rr: ^Rerun, se: ^Series, idx: int) -> f32 {
	s := samples_of(src, rr, se)
	if s.rows == false {
		return series_value(src, rr, idx, se)
	}
	row := source_csv_row_at(src, source_t_ms(src, idx))
	return row < 0 ? math.nan_f32() : csv_get(&src.csv, row, se.index)
}

@(private = "file")
plot_range :: proc(sm: ^Samples, v0, v1: f32, lo, hi: ^f32) {
	n := smp_count(sm)
	for i in smp_first(sm, v0) ..< n {
		t := smp_t(sm, i)
		if math.is_nan(t) {
			continue
		}
		if t > v1 {
			break
		}
		v := smp_v(sm, i)
		if math.is_nan(v) {
			continue
		}
		lo^ = min(lo^, v)
		hi^ = max(hi^, v)
	}
}

@(private = "file")
plot_line :: proc(r: ^sdl.Renderer, sm: ^Samples, color: sdl.Color, area: sdl.FRect, v0, v1, lo, hi: f32) {
	span := hi - lo
	n := smp_count(sm)
	cols := int(area.w)
	pts := make([dynamic]sdl.FPoint, 0, 4 * cols, context.temp_allocator)
	i := smp_first(sm, v0)
	for c in 0 ..< cols {
		ta := v0 + (v1 - v0) * f32(c) / f32(cols)
		tb := v0 + (v1 - v0) * f32(c + 1) / f32(cols)
		clo, chi := math.INF_F32, math.NEG_INF_F32
		cfirst, clast := math.nan_f32(), math.nan_f32()
		for i < n {
			t := smp_t(sm, i)
			if math.is_nan(t) == false && t >= tb {
				break
			}
			v := smp_v(sm, i)
			if math.is_nan(t) == false && t >= ta && math.is_nan(v) == false {
				if math.is_nan(cfirst) {
					cfirst = v
				}
				clast = v
				clo = min(clo, v)
				chi = max(chi, v)
			}
			i += 1
		}
		if math.is_nan(cfirst) {
			continue
		}
		x := area.x + f32(c)
		append(&pts, sdl.FPoint{x, area.y + area.h * (hi - cfirst) / span})
		append(&pts, sdl.FPoint{x, area.y + area.h * (hi - chi) / span})
		append(&pts, sdl.FPoint{x, area.y + area.h * (hi - clo) / span})
		append(&pts, sdl.FPoint{x, area.y + area.h * (hi - clast) / span})
	}
	if len(pts) >= 2 {
		sdl.SetRenderDrawColor(r, color.r, color.g, color.b, 255)
		sdl.RenderLines(r, raw_data(pts), i32(len(pts)))
	}
}

Layer :: struct {
	s:     Samples,
	color: sdl.Color,
}

draw_plot :: proc(r: ^sdl.Renderer, ly: []Layer, area: sdl.FRect, v0, v1: f32) -> (lo, hi: f32) {
	fill(r, area, SURFACE_LOW)
	lo, hi = math.INF_F32, math.NEG_INF_F32
	for &l in ly {
		plot_range(&l.s, v0, v1, &lo, &hi)
	}
	if lo > hi {
		lo, hi = 0, 1
	}
	if hi - lo < 1e-6 {
		lo -= 0.5
		hi += 0.5
	}
	m := 0.08 * (hi - lo)
	lo -= m
	hi += m

	if lo < 0 && hi > 0 {
		zy := area.y + area.h * (hi / (hi - lo))
		line(r, area.x, zy, area.x + area.w, zy, LINE_SOFT)
	}
	#reverse for &l in ly {
		plot_line(r, &l.s, l.color, area, v0, v1, lo, hi)
	}
	return
}

Histo :: struct {
	bin:         [256]u32,
	total, peak: u32,
	min, max:    int,
	otsu:        int,
	mean, sat:   f32,
}

histo_make :: proc(hs: ^Histo, px: []u8) {
	hs^ = {}
	for v in px {
		hs.bin[v] += 1
	}
	n := len(px)
	hs.total = u32(n)
	if n == 0 {
		return
	}
	sum: f64 = 0
	hs.min = 255
	for v in 0 ..< 256 {
		if hs.bin[v] == 0 {
			continue
		}
		hs.min = min(hs.min, v)
		hs.max = v
		hs.peak = max(hs.peak, hs.bin[v])
		sum += f64(v) * f64(hs.bin[v])
	}
	hs.mean = f32(sum / f64(n))
	hs.sat = f32(hs.bin[0] + hs.bin[255]) / f32(n)

	w0, sum0: f64
	best: f64 = -1
	for t in 1 ..< 256 {
		w0 += f64(hs.bin[t - 1])
		sum0 += f64(t - 1) * f64(hs.bin[t - 1])
		w1 := f64(n) - w0
		if w0 == 0 || w1 == 0 {
			continue
		}
		m0, m1 := sum0 / w0, (sum - sum0) / w1
		variance := w0 * w1 * (m0 - m1) * (m0 - m1)
		if variance > best {
			best = variance
			hs.otsu = t
		}
	}
}

histo_draw :: proc(r: ^sdl.Renderer, hs: ^Histo, area: sdl.FRect, threshold: int) {
	fill(r, area, SURFACE_LOW)
	if hs.total == 0 {
		return
	}
	top := math.sqrt(f32(hs.peak))
	bw := area.w / 256
	bars: [256]sdl.FRect
	nb := 0
	for v in 0 ..< 256 {
		if hs.bin[v] == 0 {
			continue
		}
		bh := max(1, area.h * math.sqrt(f32(hs.bin[v])) / top)
		bars[nb] = {area.x + bw * f32(v), area.y + area.h - bh, max(1, bw), bh}
		nb += 1
	}
	sdl.SetRenderDrawColor(r, MUTED.r, MUTED.g, MUTED.b, 255)
	sdl.RenderFillRects(r, &bars[0], i32(nb))
	if threshold >= 0 {
		fill(r, {area.x + bw * f32(threshold) - 1, area.y, 2, area.h}, AMBER)
	}
	fill(r, {area.x + bw * f32(hs.otsu) - 1, area.y, 2, area.h}, CYAN)
}

sharpness :: proc(y: []u8, w, h: int) -> f32 {
	sum: u64 = 0
	for row in 0 ..< h {
		p := y[row * w:(row + 1) * w]
		for x in 0 ..< w - 1 {
			d := int(p[x + 1]) - int(p[x])
			sum += u64(d * d)
		}
	}
	return f32(sum)
}
