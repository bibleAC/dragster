package main

import "core:c"

Line_Params :: struct {
	ref_frac:            f32,
	scan_top_frac:       f32,
	scan_bottom_margin:  c.int,
	polarity:            c.int,
	threshold:           c.int,
	rows:                c.int,
	otsu_min_contrast:   f32,
	otsu_max_frac:       f32,
	peak_min_contrast:   f32,
	peak_radius_frac:    f32,
	peak_max_width_frac: f32,
	peak_cut:            f32,
	edge_min:            f32,
	edge_min_score:      f32,
	edge_min_width:      c.int,
	edge_max_width_frac: f32,
	edge_smooth:         c.int,
	robust_rows:         c.int,
	robust_sigma:        f32,
	robust_min_px:       f32,
	robust_passes:       c.int,
	robust_min_kept:     c.int,
	proj_near_top:       f32,
	proj_near_bottom:    f32,
	proj_far_top:        f32,
	proj_min_contrast:   f32,
	proj_max_width_frac: f32,
}

#assert(size_of(Line_Params) == 108)

Line_Result :: struct {
	found:       bool,
	offset_px:   f32,
	heading_deg: f32,
	confidence:  f32,
}

Line_Debug :: struct {
	x, y: [LINE_DEBUG_MAX]f32,
	n:    u8,
}

#assert(size_of(Line_Result) == 16)
#assert(offset_of(Line_Result, offset_px) == 4)
#assert(size_of(Line_Debug) == 516)

Line_Detect_Fn :: #type proc "c" (
	img: [^]u8,
	w, h: c.int,
	p: ^Line_Params,
	out: ^Line_Result,
	dbg: ^Line_Debug,
) -> bool

Line_Algo :: struct {
	name: cstring,
	fn:   Line_Detect_Fn,
}

LINE_POL_AUTO :: 0
LINE_POL_DARK :: 1
LINE_POL_LIGHT :: 2

Knob_Type :: enum c.int {
	Int,
	Float,
}

Line_Knob :: struct {
	name:    cstring,
	used_by: cstring,
	type:    Knob_Type,
	offset:  c.size_t,
	min:     f32,
	max:     f32,
	step:    f32,
}

#assert(size_of(Line_Knob) == 48)

foreign import linedet "../../build/liblinedet.a"

@(default_calling_convention = "c")
foreign linedet {
	@(link_name = "line_algos")
	line_algos_first:    Line_Algo
	line_algo_count:     c.int
	line_params_default: Line_Params
	@(link_name = "line_knobs")
	line_knobs_first:    Line_Knob
	line_knob_count:     c.int

	line_knob_used_by :: proc(k: ^Line_Knob, algo_name: cstring) -> bool ---
	line_knob_get :: proc(p: ^Line_Params, k: ^Line_Knob) -> f32 ---
	line_knob_set :: proc(p: ^Line_Params, k: ^Line_Knob, v: f32) ---
}

knobs :: proc() -> []Line_Knob {
	return ([^]Line_Knob)(&line_knobs_first)[:line_knob_count]
}

algos :: proc() -> []Line_Algo {
	return ([^]Line_Algo)(&line_algos_first)[:line_algo_count]
}

algo_index :: proc(name: string) -> (i: int, ok: bool) {
	for a, j in algos() {
		if string(a.name) == name {
			return j, true
		}
	}
	return 0, false
}

frac_px :: proc(frac: f32, size: int) -> (px: int) {
	return clamp(int(frac * f32(size) + 0.5), 0, size - 1)
}

ref_row :: proc(p: Line_Params, h: int) -> (row: int) {
	return frac_px(p.ref_frac, h)
}

ref_y :: proc(p: Line_Params, h: int) -> (y: f32) {
	return f32(ref_row(p, h)) + 0.5
}
