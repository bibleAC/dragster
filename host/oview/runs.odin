package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:time"
import sdl "vendor:sdl3"

RUN_MENU_ROWS :: 40

Run_Info :: struct {
	path:   string,
	name:   string,
	algo:   string,
	note:   string,
	frames: u32,
	dur_s:  f32,
	mtime:  i64,
	csv:    bool,
}

Run_List :: struct {
	run: [dynamic]Run_Info,
}

Run_Menu_For :: enum {
	A,
	B,
}

Run_Menu :: struct {
	list:    Run_List,
	open:    bool,
	for_:    Run_Menu_For,
	n_extra: int,
	hover:   int,
	first:   int,
	box_a:   sdl.FRect,
	box_b:   sdl.FRect,
	area:    sdl.FRect,
	item:    [RUN_MENU_ROWS]sdl.FRect,
	rows:    int,
}

@(private = "file")
read_info :: proc(ri: ^Run_Info) -> bool {
	f, err := os.open(ri.path)
	if err != nil {
		return false
	}
	defer os.close(f)
	h: Header
	n, e := os.read_at(f, mem.ptr_to_bytes(&h), 0)
	if e != nil || n != size_of(Header) || h.magic != RUNLOG_MAGIC || h.version != RUNLOG_VERSION || h.record_bytes < size_of(Record) {
		return false
	}
	ri.algo = strings.clone(cstr(h.algo[:RUNLOG_NAME_LEN - 1]))
	ri.note = strings.clone(cstr(h.note[:len(h.note) - 1]))
	size, size_err := os.file_size(f)
	if size_err != nil {
		return false
	}
	count := size > i64(h.header_bytes) ? (size - i64(h.header_bytes)) / i64(h.record_bytes) : 0
	if h.record_count != 0 && i64(h.record_count) < count {
		count = i64(h.record_count)
	}
	ri.frames = u32(count)
	if count > 0 {
		first, last: Record
		n1, e1 := os.read_at(f, mem.ptr_to_bytes(&first), i64(record_offset(h, 0)))
		n2, e2 := os.read_at(f, mem.ptr_to_bytes(&last), i64(record_offset(h, u32(count - 1))))
		if e1 == nil && e2 == nil && n1 == size_of(Record) && n2 == size_of(Record) {
			ri.dur_s = f32(last.t_us - first.t_us) / 1e6
		}
	}
	return true
}

@(private = "file")
run_info_free :: proc(ri: ^Run_Info) {
	delete(ri.path)
	delete(ri.name)
	delete(ri.algo)
	delete(ri.note)
}

runs_free :: proc(l: ^Run_List) {
	for &ri in l.run {
		run_info_free(&ri)
	}
	delete(l.run)
	l.run = nil
}

runs_scan :: proc(l: ^Run_List, dir: string) {
	runs_free(l)
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		return
	}
	for fi in infos {
		if fi.type != .Regular || len(fi.name) < 4 || strings.equal_fold(fi.name[len(fi.name) - 4:], ".log") == false {
			continue
		}
		ri := Run_Info {
			path  = fmt.aprintf("%s/%s", dir, fi.name),
			name  = strings.clone(fi.name[:len(fi.name) - 4]),
			mtime = time.to_unix_seconds(fi.modification_time),
		}
		ri.csv = os.is_file(fmt.tprintf("%s.csv", ri.path[:len(ri.path) - 4]))
		if read_info(&ri) {
			append(&l.run, ri)
		} else {
			run_info_free(&ri)
		}
	}
	slice.sort_by(l.run[:], proc(x, y: Run_Info) -> bool {
		if x.mtime != y.mtime {
			return x.mtime > y.mtime
		}
		return x.name > y.name
	})
}

@(private = "file")
entries :: proc(m: ^Run_Menu) -> int {
	return m.n_extra + len(m.list.run)
}

same_file :: proc(a, b: string) -> bool {
	if len(a) == 0 || len(b) == 0 {
		return false
	}
	fa, ea := os.stat(a, context.temp_allocator)
	fb, eb := os.stat(b, context.temp_allocator)
	if ea != nil || eb != nil {
		return a == b
	}
	return fa.device == fb.device && fa.inode == fb.inode
}

run_menu_open :: proc(m: ^Run_Menu, for_: Run_Menu_For, current: string) {
	runs_scan(&m.list, "runs")
	m.open = true
	m.for_ = for_
	m.n_extra = 1
	m.hover = 0
	for ri, i in m.list.run {
		if same_file(ri.path, current) {
			m.hover = m.n_extra + i
		}
	}
	m.first = max(m.hover - RUN_MENU_ROWS / 2, 0)
}

@(private = "file")
entry_path :: proc(m: ^Run_Menu, i: int) -> string {
	return i < m.n_extra ? "" : m.list.run[i - m.n_extra].path
}

run_menu_event :: proc(
	m: ^Run_Menu,
	e: ^sdl.Event,
	b_allowed: bool,
	a_path, b_path: string,
) -> (
	used: bool,
	picked: Maybe(string),
	picked_for: Run_Menu_For,
) {
	n := entries(m)
	if m.open {
		rows := max(m.rows, 1)
		#partial switch e.type {
		case .MOUSE_MOTION:
			for i in 0 ..< m.rows {
				if in_rect(m.item[i], e.motion.x, e.motion.y) {
					m.hover = m.first + i
				}
			}
			return true, nil, m.for_
		case .MOUSE_BUTTON_DOWN:
			if e.button.button == sdl.BUTTON_LEFT {
				for i in 0 ..< m.rows {
					if in_rect(m.item[i], e.button.x, e.button.y) {
						picked = entry_path(m, m.first + i)
					}
				}
			}
			m.open = false
			return true, picked, m.for_
		case .MOUSE_WHEEL:
			m.first += e.wheel.y < 0 ? 3 : -3
			m.first = max(min(m.first, n - rows), 0)
			return true, nil, m.for_
		case .MOUSE_BUTTON_UP, .TEXT_INPUT:
			return true, nil, m.for_
		case .KEY_DOWN:
			switch e.key.key {
			case sdl.K_UP:
				m.hover = (m.hover + n - 1) % n
			case sdl.K_DOWN:
				m.hover = (m.hover + 1) % n
			case sdl.K_PAGEUP:
				m.hover = max(0, m.hover - rows)
			case sdl.K_PAGEDOWN:
				m.hover = min(n - 1, m.hover + rows)
			case sdl.K_HOME:
				m.hover = 0
			case sdl.K_END:
				m.hover = n - 1
			case sdl.K_RETURN, sdl.K_KP_ENTER:
				picked = entry_path(m, m.hover)
				m.open = false
			case sdl.K_ESCAPE, sdl.K_O, sdl.K_B:
				m.open = false
			}
			if m.hover < m.first {
				m.first = m.hover
			}
			if m.hover >= m.first + rows {
				m.first = m.hover - rows + 1
			}
			return true, picked, m.for_
		}
		return false, nil, m.for_
	}
	if e.type == .MOUSE_BUTTON_DOWN && e.button.button == sdl.BUTTON_LEFT {
		if in_rect(m.box_a, e.button.x, e.button.y) {
			run_menu_open(m, .A, a_path)
			return true, nil, .A
		}
		if b_allowed && in_rect(m.box_b, e.button.x, e.button.y) {
			run_menu_open(m, .B, b_path)
			return true, nil, .B
		}
	}
	return false, nil, m.for_
}

run_menu_draw_box :: proc(
	box: ^sdl.FRect,
	r: ^sdl.Renderer,
	x, x_right, y: f32,
	label, s: string,
	text_color: sdl.Color,
	right: string,
	open: bool,
) -> f32 {
	box^ = {x - 6, y - 4, x_right - x + 12, line_h + 6}
	fill(r, box^, open ? HOVER : RAISED)
	frame_rect(r, box^, open ? AMBER : LINE)
	lw := text_width("A ")
	text(r, x, y, FAINT, label)
	rw: f32 = 0
	if len(right) > 0 {
		text_right(r, x_right - 22, y, MUTED, right)
		rw = text_width(right) + 12
	}
	max_chars := int((x_right - 22 - x - lw - rw) / char_w)
	text(r, x + lw, y, text_color, clip_chars(s, max_chars))
	arrow_down(r, x_right - 6, y + line_h / 2 - 2, 10, TEXT)
	return y + line_h + 8
}

@(private = "file")
format_time :: proc(t: i64) -> string {
	tt := posix.time_t(t)
	tm: posix.tm
	posix.localtime_r(&tt, &tm)
	buf := make([]u8, 32, context.temp_allocator)
	n := posix.strftime(raw_data(buf), len(buf), "%m-%d %H:%M", &tm)
	return string(buf[:n])
}

run_menu_draw_list :: proc(m: ^Run_Menu, r: ^sdl.Renderer, x, x_right, bottom: f32, a_path, b_path, live_port: string) {
	if m.open == false {
		return
	}
	box := m.for_ == .A ? m.box_a : m.box_b
	ih := line_h + 4
	n := entries(m)
	top := box.y + box.h
	rows := int((bottom - top - 8 - 2 * line_h) / ih)
	rows = max(1, min(rows, n, RUN_MENU_ROWS))
	m.first = max(min(m.first, n - rows), 0)
	m.rows = rows

	m.area = {box.x, top, box.w, ih * f32(rows) + 8 + line_h * 2}
	fill(r, m.area, SURFACE_LOW)
	frame_rect(r, m.area, LINE)

	current := m.for_ == .A ? a_path : b_path
	for row in 0 ..< rows {
		i := m.first + row
		m.item[row] = {m.area.x + 1, m.area.y + 2 + ih * f32(row), m.area.w - 2, ih}
		if i == m.hover {
			fill(r, m.item[row], HOVER)
		}
		ty := m.item[row].y + 3
		if i < m.n_extra {
			label := m.for_ == .A ? fmt.tprintf("live  %s", live_port) : "none"
			text(r, x, ty, MUTED, label)
			if len(current) == 0 {
				text_right(r, x_right, ty, AMBER, "*")
			}
			continue
		}
		ri := &m.list.run[i - m.n_extra]
		algo := len(ri.algo) > 0 ? ri.algo : "?"
		right := fmt.tprintf("%6.1f s  %-10s", ri.dur_s, clip_chars(algo, 10))
		rw := text_width(right) + 14
		max_chars := int((x_right - x - rw) / char_w) - 1
		text(r, x, ty, TEXT, clip_chars(ri.name, max_chars))
		text_right(r, x_right - 14, ty, MUTED, right)
		if same_file(ri.path, current) {
			text_right(r, x_right, ty, AMBER, "*")
		}
	}

	dy := m.area.y + 6 + ih * f32(rows)
	line(r, m.area.x + 4, dy - 2, m.area.x + m.area.w - 4, dy - 2, LINE_SOFT)
	if n == m.n_extra {
		text(r, x, dy + 2, FAINT, "no run logs in runs/")
	} else if m.hover >= m.n_extra && m.hover < n {
		ri := &m.list.run[m.hover - m.n_extra]
		text(r, x, dy + 2, MUTED, fmt.tprintf("%d frames  %s%s", ri.frames, format_time(ri.mtime), ri.csv ? "  + csv" : ""))
		max_chars := int((x_right - x) / char_w)
		text(r, x, dy + 2 + line_h, FAINT, clip_chars(len(ri.note) > 0 ? ri.note : "(no note)", max_chars))
	} else {
		text(r, x, dy + 2, FAINT, fmt.tprintf("%d runs, newest first", len(m.list.run)))
	}
}
