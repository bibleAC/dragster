package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import sdl "vendor:sdl3"

TUNE_MAX_ALGOS :: 16
TUNE_MAX_ROWS :: 64
TUNE_PARAMS_DIR :: "params"
PARAMS_LEGACY :: "params.txt"
KNOB_NAME_CHARS :: 19
KNOB_VALUE_CHARS :: 6

Tune_Hit :: struct {
	knob:  int,
	row:   sdl.FRect,
	track: sdl.FRect,
}

Tune :: struct {
	n_algos:   int,
	params:    [TUNE_MAX_ALGOS]Line_Params,
	algo:      int,
	vis:       [TUNE_MAX_ROWS]int,
	n_vis:     int,
	sel:       int,
	knob_sel:  int,
	hit:       [TUNE_MAX_ROWS]Tune_Hit,
	n_hit:     int,
	drag_knob: int,
	drag_x:    f32,
	drag_w:    f32,
}

@(private = "file")
params_path :: proc(algo_name: cstring) -> string {
	return fmt.tprintf("%s/%s.txt", TUNE_PARAMS_DIR, algo_name)
}

@(private = "file")
load_params :: proc(path: string, p: ^Line_Params) -> (loaded: int) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		return 0
	}
	content := string(data)
	for l in strings.split_lines_iterator(&content) {
		fields := strings.fields(l, context.temp_allocator)
		if len(fields) < 2 {
			continue
		}
		v, ok := strconv.parse_f32(fields[1])
		if ok == false {
			break
		}
		for &k in knobs() {
			if fields[0] == string(k.name) {
				line_knob_set(p, &k, v)
				loaded += 1
			}
		}
	}
	return
}

@(private = "file")
save_params :: proc(path: string, algo_name: cstring, p: ^Line_Params) -> bool {
	b := strings.builder_make(context.temp_allocator)
	for &k in knobs() {
		if line_knob_used_by(&k, algo_name) == false {
			continue
		}
		fmt.sbprintf(&b, "%s %.6g\n", k.name, line_knob_get(p, &k))
	}
	err := os.write_entire_file(path, b.buf[:])
	if err != nil {
		fmt.eprintln(path, err)
		return false
	}
	return true
}

@(private = "file")
print_params_c :: proc(algo_name: cstring, p: ^Line_Params) {
	fmt.printfln("const line_params_t line_params_%s = {{", algo_name)
	for &k in knobs() {
		v := line_knob_get(p, &k)
		field := fmt.tprintf(".%s", k.name)
		if k.type == .Int {
			fmt.printfln("    %-21s = %d,", field, int(v))
		} else {
			fmt.printfln("    %-21s = %.4ff,", field, v)
		}
	}
	fmt.println("};")
}

tune_init :: proc(t: ^Tune) {
	t^ = {}
	t.n_algos = min(len(algos()), TUNE_MAX_ALGOS)
	t.algo = -1
	t.drag_knob = -1
	for a in 0 ..< t.n_algos {
		t.params[a] = line_params_default
		load_params(PARAMS_LEGACY, &t.params[a])
		path := params_path(algos()[a].name)
		n := load_params(path, &t.params[a])
		if n > 0 {
			fmt.printfln("loaded %d knobs from %s", n, path)
		}
	}
}

tune_params :: proc(t: ^Tune, algo: int) -> ^Line_Params {
	return &t.params[algo]
}

tune_save :: proc(t: ^Tune) -> bool {
	if t.algo < 0 {
		return false
	}
	name := algos()[t.algo].name
	ensure_dir(TUNE_PARAMS_DIR)
	path := params_path(name)
	ok := save_params(path, name, &t.params[t.algo])
	if ok {
		fmt.println("saved", path)
	}
	print_params_c(name, &t.params[t.algo])
	return ok
}

tune_select :: proc(t: ^Tune, algo: int) {
	if algo != t.algo {
		t.drag_knob = -1
	}
	t.algo = algo
	t.n_vis = 0
	if algo < 0 {
		return
	}
	for &k, i in knobs() {
		if t.n_vis < TUNE_MAX_ROWS && line_knob_used_by(&k, algos()[algo].name) {
			t.vis[t.n_vis] = i
			t.n_vis += 1
		}
	}
	t.sel = 0
	for i in 0 ..< t.n_vis {
		if t.vis[i] == t.knob_sel {
			t.sel = i
		}
	}
	if t.n_vis > 0 {
		t.knob_sel = t.vis[t.sel]
	}
}

@(private = "file")
select_knob :: proc(t: ^Tune, knob: int) {
	t.knob_sel = knob
	for i in 0 ..< t.n_vis {
		if t.vis[i] == knob {
			t.sel = i
		}
	}
}

@(private = "file")
hit_at :: proc(t: ^Tune, x, y: f32) -> ^Tune_Hit {
	for i in 0 ..< t.n_hit {
		if in_rect(t.hit[i].row, x, y) {
			return &t.hit[i]
		}
	}
	return nil
}

@(private = "file")
knob_value_at :: proc(k: ^Line_Knob, track_x, track_w, mx: f32) -> f32 {
	f := clamp((mx - track_x) / track_w, 0, 1)
	v := k.min + f * (k.max - k.min)
	return k.min + math.round((v - k.min) / k.step) * k.step
}

@(private = "file")
step_knob :: proc(p: ^Line_Params, k: ^Line_Knob, steps: f32) {
	line_knob_set(p, k, line_knob_get(p, k) + steps * k.step)
}

@(private = "file")
reset_knob :: proc(p: ^Line_Params, k: ^Line_Knob) {
	line_knob_set(p, k, line_knob_get(&line_params_default, k))
}

tune_event :: proc(t: ^Tune, r: ^sdl.Renderer, e: ^sdl.Event, keys: bool) -> bool {
	if e.type == .MOUSE_BUTTON_UP && e.button.button == sdl.BUTTON_LEFT {
		t.drag_knob = -1
	}
	if t.algo < 0 || t.n_vis == 0 {
		return false
	}
	p := &t.params[t.algo]
	kn := knobs()

	#partial switch e.type {
	case .MOUSE_BUTTON_DOWN:
		h := hit_at(t, e.button.x, e.button.y)
		if h == nil {
			return false
		}
		k := &kn[h.knob]
		select_knob(t, h.knob)
		if e.button.button == sdl.BUTTON_RIGHT {
			reset_knob(p, k)
			return true
		}
		if e.button.button == sdl.BUTTON_LEFT && in_rect(h.track, e.button.x, e.button.y) {
			t.drag_knob = h.knob
			t.drag_x = h.track.x + 8
			t.drag_w = h.track.w - 16
			line_knob_set(p, k, knob_value_at(k, t.drag_x, t.drag_w, e.button.x))
			return true
		}
		return false
	case .MOUSE_MOTION:
		if t.drag_knob < 0 {
			return false
		}
		k := &kn[t.drag_knob]
		line_knob_set(p, k, knob_value_at(k, t.drag_x, t.drag_w, e.motion.x))
		return true
	case .MOUSE_WHEEL:
		mx, my := mouse(r)
		h := hit_at(t, mx, my)
		if h == nil || e.wheel.y == 0 {
			return false
		}
		mult: f32 = sdl.GetModState() & sdl.KMOD_SHIFT != {} ? 10 : 1
		select_knob(t, h.knob)
		step_knob(p, &kn[h.knob], (e.wheel.y > 0 ? 1 : -1) * mult)
		return true
	case .KEY_DOWN:
		if keys == false {
			return false
		}
		k := &kn[t.knob_sel]
		mult: f32 = e.key.mod & sdl.KMOD_SHIFT != {} ? 10 : 1
		switch e.key.key {
		case sdl.K_UP:
			t.sel = (t.sel + t.n_vis - 1) % t.n_vis
			t.knob_sel = t.vis[t.sel]
		case sdl.K_DOWN:
			t.sel = (t.sel + 1) % t.n_vis
			t.knob_sel = t.vis[t.sel]
		case sdl.K_EQUALS, sdl.K_PLUS, sdl.K_KP_PLUS:
			step_knob(p, k, mult)
			return true
		case sdl.K_MINUS, sdl.K_KP_MINUS:
			step_knob(p, k, -mult)
			return true
		case sdl.K_BACKSPACE:
			reset_knob(p, k)
			return true
		case sdl.K_X:
			p^ = line_params_default
			return true
		}
	}
	return false
}

@(private = "file")
format_knob :: proc(k: ^Line_Knob, v: f32) -> string {
	if string(k.name) == "polarity" {
		pol := int(v)
		return pol == LINE_POL_DARK ? "dark" : pol == LINE_POL_LIGHT ? "light" : "auto"
	}
	if k.type == .Int {
		return fmt.tprintf("%d", int(v))
	}
	switch {
	case k.step >= 1:
		return fmt.tprintf("%.0f", v)
	case k.step >= 0.1:
		return fmt.tprintf("%.1f", v)
	case k.step >= 0.01:
		return fmt.tprintf("%.2f", v)
	}
	return fmt.tprintf("%.3f", v)
}

@(private = "file")
knob_frac :: proc(k: ^Line_Knob, v: f32) -> f32 {
	if k.max <= k.min {
		return 0
	}
	return clamp((v - k.min) / (k.max - k.min), 0, 1)
}

@(private = "file")
draw_slider :: proc(r: ^sdl.Renderer, t: sdl.FRect, k: ^Line_Knob, v, dv: f32, changed, active: bool) {
	cy := t.y + t.h / 2
	hx := t.x + t.w * knob_frac(k, v)
	dx := t.x + t.w * knob_frac(k, dv)
	fill(r, {t.x, cy - 2, t.w, 4}, LINE)
	fill(r, {t.x, cy - 2, hx - t.x, 4}, changed ? AMBER : TEAL)
	fill(r, {dx - 1, cy - 6, 2, 12}, MUTED)
	fill(r, {hx - 3, cy - 7, 6, 14}, active ? AMBER_LIGHT : TEXT)
}

tune_draw :: proc(t: ^Tune, r: ^sdl.Renderer, x, x_right, y: f32, max_rows: int) {
	t.n_hit = 0
	if t.algo < 0 || max_rows < 1 {
		return
	}
	p := &t.params[t.algo]
	kn := knobs()
	more := t.n_vis > max_rows
	rows := more ? max_rows - 1 : t.n_vis
	first := t.sel >= rows ? t.sel - rows + 1 : 0

	track_x := x + char_w * KNOB_NAME_CHARS + 10
	track_r := x_right - char_w * KNOB_VALUE_CHARS - 12

	for i in 0 ..< rows {
		if t.n_hit >= TUNE_MAX_ROWS {
			break
		}
		vi := first + i
		k := &kn[t.vis[vi]]
		v := line_knob_get(p, k)
		dv := line_knob_get(&line_params_default, k)
		changed := abs(v - dv) > 0.5 * k.step
		ry := y + line_h * f32(i)
		row := sdl.FRect{x - 6, ry - 3, x_right - x + 12, line_h}

		if vi == t.sel {
			fill(r, row, HOVER)
			fill(r, {row.x, row.y, 3, row.h}, AMBER)
		}
		c := changed ? AMBER : TEXT
		text(r, x, ry, c, string(k.name))
		text_right(r, x_right, ry, c, format_knob(k, v))

		track := sdl.FRect{track_x, row.y, track_r - track_x, row.h}
		draw_slider(r, track, k, v, dv, changed, t.vis[vi] == t.drag_knob)
		t.hit[t.n_hit] = {
			knob  = t.vis[vi],
			row   = row,
			track = {track.x - 8, track.y, track.w + 16, track.h},
		}
		t.n_hit += 1
	}
	if more {
		text(r, x, y + line_h * f32(rows), FAINT, fmt.tprintf("%d-%d of %d", first + 1, first + rows, t.n_vis))
	}
}

Algo_Menu :: struct {
	n_algos: int,
	extra:   string,
	open:    bool,
	hover:   int,
	box:     sdl.FRect,
	item:    [TUNE_MAX_ALGOS + 1]sdl.FRect,
}

algo_menu_entries :: proc(m: ^Algo_Menu) -> int {
	return m.n_algos + (len(m.extra) > 0 ? 1 : 0)
}

algo_menu_event :: proc(m: ^Algo_Menu, r: ^sdl.Renderer, e: ^sdl.Event, sel: ^int) -> bool {
	n := algo_menu_entries(m)
	if m.open {
		#partial switch e.type {
		case .MOUSE_MOTION:
			for i in 0 ..< n {
				if in_rect(m.item[i], e.motion.x, e.motion.y) {
					m.hover = i
				}
			}
			return true
		case .MOUSE_BUTTON_DOWN:
			for i in 0 ..< n {
				if in_rect(m.item[i], e.button.x, e.button.y) {
					sel^ = i
				}
			}
			m.open = false
			return true
		case .MOUSE_WHEEL:
			return true
		case .KEY_DOWN:
			switch e.key.key {
			case sdl.K_UP:
				m.hover = (m.hover + n - 1) % n
				return true
			case sdl.K_DOWN:
				m.hover = (m.hover + 1) % n
				return true
			case sdl.K_RETURN, sdl.K_KP_ENTER:
				sel^ = m.hover
				m.open = false
				return true
			case sdl.K_ESCAPE:
				m.open = false
				return true
			}
		}
		return false
	}
	if e.type == .MOUSE_BUTTON_DOWN && e.button.button == sdl.BUTTON_LEFT && in_rect(m.box, e.button.x, e.button.y) {
		m.open = true
		m.hover = sel^
		return true
	}
	if e.type == .MOUSE_WHEEL && e.wheel.y != 0 {
		mx, my := mouse(r)
		if in_rect(m.box, mx, my) {
			sel^ = (sel^ + (e.wheel.y < 0 ? 1 : n - 1)) % n
			return true
		}
	}
	return false
}

@(private = "file")
entry_name :: proc(m: ^Algo_Menu, i: int) -> string {
	return i < m.n_algos ? string(algos()[i].name) : m.extra
}

algo_menu_draw_box :: proc(m: ^Algo_Menu, r: ^sdl.Renderer, x, x_right, y: f32, sel: int, name_color: sdl.Color) -> f32 {
	m.box = {x - 6, y - 4, x_right - x + 12, line_h + 6}
	fill(r, m.box, m.open ? HOVER : RAISED)
	frame_rect(r, m.box, m.open ? AMBER : LINE)
	if sel < m.n_algos {
		text(r, x, y, name_color, entry_name(m, sel))
		text_right(r, x_right - 22, y, MUTED, fmt.tprintf("%d / %d", sel + 1, m.n_algos))
	} else {
		text(r, x, y, TEXT, entry_name(m, sel))
	}
	arrow_down(r, x_right - 6, y + line_h / 2 - 2, 10, TEXT)
	return y + line_h + 8
}

algo_menu_draw_list :: proc(m: ^Algo_Menu, r: ^sdl.Renderer, x, x_right: f32, sel: int) {
	if m.open == false {
		return
	}
	n := algo_menu_entries(m)
	ih := line_h + 4
	list := sdl.FRect{m.box.x, m.box.y + m.box.h, m.box.w, ih * f32(n) + 4}
	fill(r, list, SURFACE_LOW)
	frame_rect(r, list, LINE)
	for i in 0 ..< n {
		m.item[i] = {list.x + 1, list.y + 2 + ih * f32(i), list.w - 2, ih}
		if i == m.hover {
			fill(r, m.item[i], HOVER)
		}
		ty := m.item[i].y + 3
		if i < m.n_algos {
			text(r, x, ty, algo_color(i), entry_name(m, i))
			text_right(r, x_right - 22, ty, FAINT, fmt.tprintf("%d", i + 1))
		} else {
			text(r, x, ty, TEXT, entry_name(m, i))
		}
		if i == sel {
			text_right(r, x_right, ty, AMBER, "*")
		}
	}
}
