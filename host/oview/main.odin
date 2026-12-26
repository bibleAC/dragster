package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import sdl "vendor:sdl3"

LIVE_FRAMES :: 1440
LIVE_SPAN_MS :: 5000.0
SIDEBAR_W :: 480.0
LABEL_W :: 200.0
PLOT_H :: 46.0
PLOT_H_MAX :: 150.0
PLOT_GAP :: 4.0
TIMELINE_H :: 14.0

@(rodata)
SPEEDS := [?]f32{0.05, 0.1, 0.25, 0.5, 1, 2, 4}

Tab :: enum {
	Detect,
	Camera,
	Run,
	Keys,
}

@(rodata)
TAB_NAMES := [Tab]string {
	.Detect = "DETECT",
	.Camera = "CAMERA",
	.Run    = "RUN",
	.Keys   = "KEYS",
}

@(rodata)
KEY_HELP := [?][2]string {
	{"Space", "play / pause"},
	{"[ ]  or  , .", "playback speed"},
	{"Left Right", "frame (Shift: 10)"},
	{"Home End", "first / last frame"},
	{"Z", "plots: whole run"},
	{"A  Shift+A", "next / previous algorithm"},
	{"D", "detection on / off"},
	{"E  Shift+E", "next / prev PC-robot diff"},
	{"O", "open another run (or live)"},
	{"B", "pick run B to compare"},
	{"J K", "shift B 10 ms (Shift: 100)"},
	{"S", "save the frame as PGM"},
	{"W", "plot window as a log"},
	{"V  Shift+V", "video: frames / window"},
	{"P", "save knobs / camera"},
	{"R", "reset best sharpness"},
	{"Tab  1-4", "switch tab"},
	{"T  C", "detect / camera tab"},
	{"Q  Esc", "quit"},
}

NO_SEQ :: max(u32)

Keep :: struct {
	live_port:   string,
	detect_on:   bool,
	tab:         Tab,
	menu:        Run_Menu,
	b_open:      bool,
	b_path:      string,
	b_csv:       string,
	b:           Source,
	b_shift:     f32,
	b_gen:       int,
	b_image:     Image,
	b_shown_seq: u32,
}

b_load :: proc(k: ^Keep, path: string) {
	if k.b_open {
		source_close(&k.b)
	}
	k.b_open = false
	delete(k.b_path)
	delete(k.b_csv)
	k.b_path = ""
	k.b_csv = ""
	k.b_shift = 0
	k.b_shown_seq = NO_SEQ
	k.b_gen += 1
	if len(path) == 0 {
		return
	}
	k.b_path = strings.clone(path)
	if source_open_log(&k.b, k.b_path) == false {
		source_close(&k.b)
		delete(k.b_path)
		k.b_path = ""
		return
	}
	k.b_csv = fmt.aprintf("%s.csv", stem(k.b_path))
	if os.is_file(k.b_csv) {
		source_attach_csv(&k.b, k.b_csv)
	}
	k.b_open = true
}

keep_close :: proc(k: ^Keep) {
	b_load(k, "")
	image_destroy(&k.b_image)
	runs_free(&k.menu.list)
}

match_series :: proc(se: ^Series, list: []Series) -> int {
	if se.kind == .Pc {
		return -1
	}
	for &l, k in list {
		if l.kind == se.kind && (se.kind == .Fixed ? l.index == se.index : l.name == se.name) {
			return k
		}
	}
	return -1
}

b_index_at :: proc(k: ^Keep, t_a: f32) -> int {
	if k.b_open == false {
		return -1
	}
	n := source_count(&k.b)
	t := t_a - k.b_shift
	if n == 0 || t < source_t_ms(&k.b, 0) - 1 || t > source_t_ms(&k.b, n - 1) + 1 {
		return -1
	}
	return source_index_at(&k.b, t)
}

Session_Result :: enum {
	Quit,
	Next,
	Error,
}

set_title :: proc(win: ^sdl.Window, s: string) {
	sdl.SetWindowTitle(win, strings.clone_to_cstring(s, context.temp_allocator))
}

menu_open_for :: proc(m: ^Run_Menu, f: Run_Menu_For) -> bool {
	return m.open && m.for_ == f
}

session :: proc(win: ^sdl.Window, ren: ^sdl.Renderer, arg, csv_arg: string, keep: ^Keep) -> (result: Session_Result, next: string) {
	live := os.is_file(arg) == false
	csv_only := live == false && len(arg) > 4 && strings.equal_fold(arg[len(arg) - 4:], ".csv")

	src: Source
	if live {
		source_init_live(&src, LIVE_FRAMES)
		src.h.channel_count = 1
		set_name(src.h.channel[0][:], "sharpness")
	} else if (csv_only ? source_open_csv(&src, arg) : source_open_log(&src, arg)) == false {
		source_close(&src)
		return .Error, ""
	}
	defer source_close(&src)

	csv_path: string
	defer delete(csv_path)
	if live == false && csv_only == false {
		csv_path = len(csv_arg) > 0 ? strings.clone(csv_arg) : fmt.aprintf("%s.csv", stem(arg))
		if os.is_file(csv_path) {
			source_attach_csv(&src, csv_path)
		} else if len(csv_arg) > 0 {
			fmt.eprintln(csv_path, "not found")
		}
	}

	tune: Tune
	tune_init(&tune)
	n_algos := tune.n_algos
	if n_algos == 0 {
		fmt.eprintln("no algorithms in line_algos[]")
		return .Error, ""
	}

	robot_algo := -1
	robot_params := &line_params_default
	if live == false {
		for a in 0 ..< n_algos {
			if string(algos()[a].name) == cstr(src.h.algo[:]) {
				robot_algo = a
			}
		}
		if src.h.params_bytes == size_of(Line_Params) {
			robot_params = &src.h.params
			if robot_algo >= 0 {
				tune_params(&tune, robot_algo)^ = src.h.params
			}
		}
	}

	win_title := fmt.aprintf("oview - %s", arg)
	defer delete(win_title)
	set_title(win, win_title)

	shared := Shared {
		port = arg,
	}
	serial: ^thread.Thread
	if live {
		serial = serial_start(&shared)
	}
	defer serial_stop(&shared, serial)
	incoming: Frame
	defer frame_free(&incoming)

	image: Image
	defer image_destroy(&image)

	series := make_series(&src)
	defer delete(series)
	n_series := len(series)
	n_csv_series := 0
	for se in series {
		if se.kind == .Csv {
			n_csv_series += 1
		}
	}

	cur_seq: u32 = 0
	shown_seq: u32 = NO_SEQ
	paused := live == false
	play_t: f32 = 0
	speed_i := 4
	view0: f32 = 0
	view1: f32 = live ? LIVE_SPAN_MS : 1
	view_set := live
	plot_first := 0
	scrubbing := false
	timeline, plots, labels: sdl.FRect
	shot_rect: sdl.Rect
	exp: Export
	defer export_finish(&exp, true)
	last_tick := sdl.GetTicks()

	detect_on := keep.detect_on
	algo_sel := robot_algo >= 0 ? robot_algo : 0
	menu := Algo_Menu {
		n_algos = n_algos,
		extra   = "all (compare)",
	}
	det: [TUNE_MAX_ALGOS]Detection
	det_dirty := true
	sharp, best: f32
	tab_rect: [Tab]sdl.FRect
	cam: Cam
	cam_init(&cam)
	cam_err := ""
	defer keep.detect_on = detect_on
	b_allowed := live == false && csv_only == false
	b_series: [dynamic]Series
	defer delete(b_series)
	b_gen_seen := -1
	b_match := make([]int, max(n_series, 1))
	defer delete(b_match)
	b_image := &keep.b_image
	keep.b_shown_seq = NO_SEQ
	histo: Histo
	rerun := Rerun {
		algo = -1,
	}
	defer rerun_free(&rerun)
	px: []u8

	status := ""
	frames_this_second := 0
	fps: f32 = 0
	fps_t0 := sdl.GetTicks()
	last_us: u32 = 0

	stats := Stats {
		on = len(os.get_env("VIEW_STATS", context.temp_allocator)) > 0,
		t0 = sdl.GetTicksNS(),
	}

	main_loop: for {
		frame_t0 := sdl.GetTicksNS()
		single := algo_sel < n_algos
		tune_select(&tune, single ? algo_sel : -1)
		cur := single ? tune_params(&tune, algo_sel) : nil
		n := source_count(&src)
		idx := source_find_seq(&src, cur_seq)
		new_idx := idx
		jumped := false

		quit := false
		e: sdl.Event
		for sdl.PollEvent(&e) {
			if e.type == .QUIT {
				quit = true
			}
			sdl.ConvertEventToRenderCoordinates(ren, &e)

			used, picked, picked_for := run_menu_event(&keep.menu, &e, b_allowed, live ? "" : src.path, keep.b_path)
			if used {
				menu.open = false
				if p, has := picked.?; has {
					if picked_for == .B {
						b_load(keep, p)
					} else if live ? len(p) > 0 : p != src.path {
						next = strings.clone(p)
						result = .Next
						quit = true
					}
				}
				continue
			}
			before := algo_sel
			if algo_menu_event(&menu, ren, &e, &algo_sel) {
				if algo_sel != before {
					det_dirty = true
				}
				continue
			}
			if e.type == .MOUSE_BUTTON_DOWN && e.button.button == sdl.BUTTON_LEFT {
				hit := false
				for rc, t in tab_rect {
					if in_rect(rc, e.button.x, e.button.y) {
						keep.tab = t
						hit = true
					}
				}
				if hit {
					continue
				}
			}
			if live && keep.tab == .Camera && cam_event(&cam, ren, &e, true) {
				continue
			}
			if keep.tab == .Detect && tune_event(&tune, ren, &e, true) {
				det_dirty = true
				continue
			}

			#partial switch e.type {
			case .MOUSE_BUTTON_DOWN:
				if e.button.button == sdl.BUTTON_LEFT &&
				   n > 0 &&
				   exp.on == false &&
				   (in_rect(timeline, e.button.x, e.button.y) || in_rect(plots, e.button.x, e.button.y)) {
					scrubbing = true
				}
			case .MOUSE_BUTTON_UP:
				if e.button.button == sdl.BUTTON_LEFT {
					scrubbing = false
				}
			case .MOUSE_WHEEL:
				mx, my := mouse(ren)
				if in_rect(labels, mx, my) {
					plot_first += e.wheel.y < 0 ? 1 : -1
				} else if in_rect(plots, mx, my) && e.wheel.y != 0 && n > 1 {
					t_lo, t_hi := source_t_ms(&src, 0), source_t_ms(&src, n - 1)
					f: f32 = e.wheel.y > 0 ? 0.8 : 1.25
					following := live && paused == false
					a, b: f32
					if following {
						b = view1
						a = b - (view1 - view0) * f
					} else {
						tm := view0 + (view1 - view0) * (mx - plots.x) / plots.w
						a = tm - (tm - view0) * f
						b = tm + (view1 - tm) * f
					}
					if b - a < 20 {
						mid := (a + b) / 2
						a, b = mid - 10, mid + 10
					}
					if b - a > t_hi - t_lo && live == false {
						a, b = t_lo, t_hi
					}
					if a < t_lo && following == false {
						b += t_lo - a
						a = t_lo
					}
					if b > t_hi && following == false {
						a -= b - t_hi
						b = t_hi
					}
					view0, view1 = a, b
				}
			case .TEXT_INPUT:
				switch string(e.text.text) {
				case "[":
					speed_i = max(speed_i - 1, 0)
				case "]":
					speed_i = min(speed_i + 1, len(SPEEDS) - 1)
				}
			case .KEY_DOWN:
				k := e.key.key
				shift := e.key.mod & sdl.KMOD_SHIFT != {}
				step := shift ? 10 : 1
				if exp.on {
					if k == sdl.K_ESCAPE || k == sdl.K_Q {
						export_finish(&exp, true)
						set_title(win, win_title)
					}
					break
				}
				switch k {
				case sdl.K_V:
					if n == 0 || csv_only {
						break
					}
					a := source_index_at(&src, view0)
					b := max(source_index_at(&src, view1), a)
					span := source_t_ms(&src, b) - source_t_ms(&src, a)
					rate: f32 = b > a && span > 0 ? f32(b - a) * 1000 / span : 20
					ow, oh: i32
					sdl.GetRenderOutputSize(ren, &ow, &oh)
					whole := sdl.Rect{0, 0, ow, oh}
					rc := whole
					if shift == false && sdl.GetRectIntersection(shot_rect, whole, &rc) == false {
						rc = whole
					}
					if export_start(&exp, base_name(live ? "live" : src.path), a, b, source_seq(&src, a), rc, rate) {
						paused = true
						scrubbing = false
					}
				case sdl.K_ESCAPE, sdl.K_Q:
					quit = true
				case sdl.K_SPACE:
					if live == false {
						if paused && idx == n - 1 {
							new_idx = 0
						}
						play_t = source_t_ms(&src, new_idx)
					}
					paused = paused == false
				case sdl.K_RIGHT:
					new_idx = idx + step
					jumped = true
				case sdl.K_LEFT:
					new_idx = idx - step
					jumped = true
				case sdl.K_HOME:
					new_idx = 0
					jumped = true
				case sdl.K_END:
					new_idx = n - 1
					jumped = true
				case sdl.K_COMMA:
					speed_i = max(speed_i - 1, 0)
				case sdl.K_PERIOD:
					speed_i = min(speed_i + 1, len(SPEEDS) - 1)
				case sdl.K_A:
					steps := n_algos + 1
					algo_sel = (algo_sel + (shift ? steps - 1 : 1)) % steps
					det_dirty = true
				case sdl.K_D:
					detect_on = detect_on == false
					det_dirty = true
				case sdl.K_T:
					keep.tab = .Detect
				case sdl.K_F, sdl.K_H, sdl.K_C:
					keep.tab = .Camera
				case sdl.K_TAB:
					nt := len(Tab)
					keep.tab = Tab((int(keep.tab) + (shift ? nt - 1 : 1)) % nt)
				case sdl.K_1, sdl.K_2, sdl.K_3, sdl.K_4:
					keep.tab = Tab(int(k - sdl.K_1))
				case sdl.K_O:
					menu.open = false
					run_menu_open(&keep.menu, .A, live ? "" : src.path)
				case sdl.K_B:
					if b_allowed {
						menu.open = false
						run_menu_open(&keep.menu, .B, keep.b_path)
					}
				case sdl.K_J, sdl.K_K:
					if keep.b_open && b_allowed {
						dir: f32 = k == sdl.K_K ? 1 : -1
						keep.b_shift += dir * (shift ? 100 : 10)
						keep.b_shown_seq = NO_SEQ
					}
				case sdl.K_E:
					if rerun.algo >= 0 && n > 0 {
						dir := shift ? n - 1 : 1
						for j in 1 ..< n {
							i := (idx + dir * j) % n
							if rerun_disagrees(&rerun, &src, i) {
								new_idx = i
								jumped = true
								break
							}
						}
					}
				case sdl.K_R:
					best = sharp
				case sdl.K_P:
					if live && keep.tab == .Camera {
						cam_save(&cam)
					} else {
						tune_save(&tune)
					}
				case sdl.K_Z:
					if n > 1 {
						view0 = source_t_ms(&src, 0)
						view1 = source_t_ms(&src, n - 1)
						if live && paused == false {
							view0 = view1 - max(view1 - view0, LIVE_SPAN_MS)
						}
					}
				case sdl.K_S:
					if px != nil {
						dir := os.is_dir("images/real") ? "images/real/" : ""
						name := fmt.tprintf("%s%s_%05d.pgm", dir, base_name(live ? "live" : src.path), cur_seq)
						if pgm_write(name, px, int(src.h.width), int(src.h.height)) {
							fmt.println("saved", name)
						}
					}
				case sdl.K_W:
					if n == 0 || csv_only || ensure_dir("runs") == false {
						break
					}
					a := source_index_at(&src, view0)
					b := max(source_index_at(&src, view1), a)
					base := base_name(live ? "live" : src.path)
					name := next_free_name("runs", base, ".log")
					algo: Maybe(string)
					params: Maybe(Line_Params)
					note := fmt.tprintf("cut from %s", base)
					if live {
						algo = single ? string(algos()[algo_sel].name) : ""
						params = single ? cur^ : line_params_default
						note = "recorded live by view"
					}
					if source_save(&src, name, a, b, algo, params, note) {
						fmt.printfln("saved %s (%d frames)", name, b - a + 1)
					}
					shown_seq = NO_SEQ
				}
			}
		}
		if quit {
			break main_loop
		}

		if keep.b_gen != b_gen_seen {
			b_gen_seen = keep.b_gen
			delete(b_series)
			b_series = keep.b_open ? make_series(&keep.b) : nil
			for &se, k in series {
				b_match[k] = match_series(&se, b_series[:])
			}
			keep.b_shown_seq = NO_SEQ
		}

		single = algo_sel < n_algos
		tune_select(&tune, single ? algo_sel : -1)
		cur = single ? tune_params(&tune, algo_sel) : nil

		if live {
			got := false
			{
				sync.guard(&shared.lock)
				if shared.fresh {
					incoming, shared.latest = shared.latest, incoming
					shared.fresh = false
					got = true
				}
				status = strings.clone(shared.status, context.temp_allocator)
				shared.cam_on = keep.tab == .Camera
				for i in 0 ..< cam.n_ops {
					op := cam.ops[i]
					j := 0
					for j < shared.n_cam_ops && shared.cam_ops[j].reg != op.reg {
						j += 1
					}
					if j < CAM_MAX_OPS {
						shared.cam_ops[j] = op
						if j == shared.n_cam_ops {
							shared.n_cam_ops += 1
						}
					}
					shared.cam_reg[op.reg] = op.val
				}
				cam.n_ops = 0
				cam.reg = shared.cam_reg
				cam.have = shared.cam_have
				cam_err = shared.cam_err
			}

			if got {
				frames_this_second += 1
				now_us := u32(sdl.GetTicksNS() / 1000)
				if paused == false {
					rec: Record
					rec.t_us = now_us
					rec.frame_no = src.next_seq
					rec.loop_us = last_us != 0 ? now_us - last_us : 0
					rec.flags = {.Pixels}
					if detect_on && single {
						d: Detection
						run_detection(algos()[algo_sel], incoming.pixels[:], incoming.w, incoming.h, cur^, &d)
						set_detection(&rec, d.res, d.dbg)
						rec.detect_us = u32(d.us)
					}
					rec.channel[0] = sharpness(incoming.pixels[:], incoming.w, incoming.h)
					source_push(&src, incoming.pixels[:], incoming.w, incoming.h, rec)
					n = source_count(&src)
					new_idx = n - 1
				}
				last_us = now_us
			}
			now := sdl.GetTicks()
			if now - fps_t0 >= 1000 {
				fps = f32(frames_this_second) * 1000 / f32(now - fps_t0)
				frames_this_second = 0
				fps_t0 = now
			}
		}

		if scrubbing && n > 0 {
			mx, my := mouse(ren)
			t0, t1 := source_t_ms(&src, 0), source_t_ms(&src, n - 1)
			t: f32
			if my < timeline.y + timeline.h + 2 {
				t = t0 + (t1 - t0) * (mx - timeline.x) / timeline.w
			} else {
				t = view0 + (view1 - view0) * (mx - plots.x) / plots.w
			}
			new_idx = source_index_at(&src, t)
			jumped = true
		}
		if jumped {
			paused = true
		}

		now := sdl.GetTicks()
		if live == false && paused == false && n > 0 {
			play_t += f32(now - last_tick) * SPEEDS[speed_i]
			new_idx = source_index_at(&src, play_t)
			if play_t >= source_t_ms(&src, n - 1) {
				paused = true
				new_idx = n - 1
			}
		}
		last_tick = now

		if n > 0 {
			idx = clamp(new_idx, 0, n - 1)
			cur_seq = source_seq(&src, idx)

			t_lo, t_hi := source_t_ms(&src, 0), source_t_ms(&src, n - 1)
			if view_set == false {
				view0 = t_lo
				view1 = t_hi > t_lo ? t_hi : t_lo + 1
				view_set = true
			}
			span := view1 - view0
			tc := source_t_ms(&src, idx)
			if live && paused == false {
				view1 = t_hi
				view0 = t_hi - span
			} else if tc < view0 || tc > view1 {
				view0 = tc - (tc > view1 ? 0.9 : 0.1) * span
				if view0 + span > t_hi {
					view0 = t_hi - span
				}
				view0 = max(view0, t_lo)
				view1 = view0 + span
			}
		}

		if exp.on && n > 0 {
			paused = true
			idx = min(exp.cur, n - 1)
			cur_seq = source_seq(&src, idx)
		}

		if n > 0 && cur_seq != shown_seq {
			px = source_pixels(&src, idx)
			if px != nil {
				if image_update(ren, &image, px, int(src.h.width), int(src.h.height)) == false {
					break main_loop
				}
				sharp = sharpness(px, int(src.h.width), int(src.h.height))
				histo_make(&histo, px)
				best = max(best, sharp)
			}
			shown_seq = cur_seq
			det_dirty = true
		}
		if det_dirty {
			det = {}
			if detect_on && px != nil {
				for a in 0 ..< n_algos {
					if single == false || a == algo_sel {
						run_detection(algos()[a], px, int(src.h.width), int(src.h.height), tune_params(&tune, a)^, &det[a])
					}
				}
			}
			det_dirty = false
		}

		if live == false && csv_only == false {
			on := detect_on && single && src.h.pixel_bytes > 0
			rerun_set(&rerun, &src, on ? algo_sel : -1, cur)
			rerun_step(&rerun, &src, 2_000_000)
		}

		b_on := b_allowed && keep.b_open
		b_idx := b_on && n > 0 ? b_index_at(keep, source_t_ms(&src, idx)) : -1
		b_px := false
		if b_idx >= 0 {
			bseq := source_seq(&keep.b, b_idx)
			if bseq != keep.b_shown_seq {
				p := source_pixels(&keep.b, b_idx)
				if p != nil && image_update(ren, b_image, p, int(keep.b.h.width), int(keep.b.h.height)) == false {
					break main_loop
				}
				keep.b_shown_seq = p != nil ? bseq : NO_SEQ - 1
			}
			b_px = keep.b_shown_seq == bseq && b_image.tex != nil
		}
		b_res: Line_Result
		b_dbg: Line_Debug
		if b_idx >= 0 {
			get_detection(source_rec(&keep.b, b_idx), &b_res, &b_dbg)
		}

		rec: ^Record = n > 0 ? source_rec(&src, idx) : nil
		robot_res: Line_Result
		robot_dbg: Line_Debug
		if live == false && rec != nil {
			get_detection(rec, &robot_res, &robot_dbg)
		}

		ow, oh: i32
		sdl.GetRenderOutputSize(ren, &ow, &oh)
		OW, OH := f32(ow), f32(oh)
		sb_x := OW - SIDEBAR_W
		img_hh: f32 = csv_only ? 0 : max(160, OH * 0.52)
		split := b_on && keep.b.h.pixel_bytes > 0
		img_area := sdl.FRect{0, 0, split ? sb_x / 2 : sb_x, img_hh}
		shot: sdl.FRect
		timeline = {PAD + LABEL_W, img_hh + 10, sb_x - 2 * PAD - LABEL_W, TIMELINE_H}
		plots_y := timeline.y + timeline.h + 10
		plots_h := OH - plots_y - line_h - 8
		rows := max(1, int((plots_h + PLOT_GAP) / (PLOT_H + PLOT_GAP)))
		plot_h: f32 = PLOT_H
		if n_series > 0 && n_series <= rows {
			plot_h = min(PLOT_H_MAX, (plots_h + PLOT_GAP) / f32(n_series) - PLOT_GAP)
		}
		plot_first = max(min(plot_first, n_series - rows), 0)
		shown := min(rows, n_series - plot_first)
		plots = {timeline.x, plots_y, timeline.w, f32(shown) * (plot_h + PLOT_GAP)}
		labels = {PAD, plots_y, LABEL_W, plots.h}

		fill(ren, {0, 0, OW, OH}, DESK)

		W, H := int(src.h.width), int(src.h.height)
		if px != nil && image.tex != nil {
			dst := fit_rect(W, H, {img_area.x + 8, img_area.y + 8, img_area.w - 16, img_area.h - 8})
			sdl.RenderTexture(ren, image.tex, nil, &dst)
			shot = dst
			frame_rect(ren, {dst.x - 1, dst.y - 1, dst.w + 2, dst.h + 2}, LINE)
			draw_ref_row(ren, dst, W, H, single ? cur^ : robot_params^)
			if detect_on {
				if single == false {
					for a in 0 ..< n_algos {
						draw_detection(ren, dst, W, H, tune_params(&tune, a)^, det[a].res, det[a].dbg, algo_color(a), false)
					}
				} else {
					draw_detection(ren, dst, W, H, cur^, det[algo_sel].res, det[algo_sel].dbg, live ? ORANGE : TEAL, live)
				}
			}
			if live == false {
				draw_detection(ren, dst, W, H, robot_params^, robot_res, robot_dbg, ORANGE, true)
			}
			if exp.on {
				stamp := fmt.tprintf("%s  %.3f s  #%d", base_name(live ? "live" : src.path), source_t_ms(&src, idx) / 1000, idx + 1)
				sw := text_width(stamp) + 12
				fill(ren, {dst.x, dst.y + dst.h - line_h - 4, sw, line_h + 4}, SURFACE)
				text(ren, dst.x + 6, dst.y + dst.h - line_h - 2, TEXT, stamp)
			}
			if split {
				fill(ren, {dst.x, dst.y, text_width("A") + 12, line_h + 4}, SURFACE)
				text(ren, dst.x + 6, dst.y + 2, TEXT, "A")
			}
		} else if csv_only == false {
			text(ren, PAD + 8, PAD + 8, FAINT, n == 0 ? "no image yet" : "no pixels logged for this frame")
		}
		if split {
			bh := &keep.b.h
			b_area := sdl.FRect{img_area.w, 0, img_area.w, img_hh}
			dst := fit_rect(int(bh.width), int(bh.height), {b_area.x + 8, b_area.y + 8, b_area.w - 16, b_area.h - 8})
			if b_px {
				sdl.RenderTexture(ren, b_image.tex, nil, &dst)
				bp := bh.params_bytes == size_of(Line_Params) ? bh.params : line_params_default
				draw_ref_row(ren, dst, int(bh.width), int(bh.height), bp)
				draw_detection(ren, dst, int(bh.width), int(bh.height), bp, b_res, b_dbg, ORANGE, true)
			} else {
				fill(ren, dst, SURFACE_LOW)
				msg := b_idx < 0 ? "B has no frame at this time" : "no pixels logged for this frame"
				text(ren, dst.x + 8, dst.y + line_h + 12, FAINT, msg)
			}
			frame_rect(ren, {dst.x - 1, dst.y - 1, dst.w + 2, dst.h + 2}, B_COLOR)
			if shot.w > 0 {
				_ = sdl.GetRectUnionFloat(shot, dst, &shot)
			} else {
				shot = dst
			}
			fill(ren, {dst.x, dst.y, text_width("B") + 12, line_h + 4}, SURFACE)
			text(ren, dst.x + 6, dst.y + 2, B_COLOR, "B")
		}

		if shot.w > 0 {
			shot_rect = {i32(shot.x) - 4, i32(shot.y) - 4, i32(shot.w) + 8, i32(shot.h) + 8}
		} else {
			shot_rect = {0, 0, i32(sb_x), i32(img_hh)}
		}

		fill(ren, timeline, RAISED)
		if n > 0 {
			t0, t1 := source_t_ms(&src, 0), source_t_ms(&src, n - 1)
			tspan := t1 > t0 ? t1 - t0 : 1
			lost_rc := make([dynamic]sdl.FRect, context.temp_allocator)
			diff_rc := make([dynamic]sdl.FRect, context.temp_allocator)
			drop_rc := make([dynamic]sdl.FRect, context.temp_allocator)
			mark_lost := csv_only == false && detect_on && (live ? single : true)
			for i in 0 ..< n {
				r := source_rec(&src, i)
				x := timeline.x + timeline.w * (source_t_ms(&src, i) - t0) / tspan
				dropped := i > 0 && r.dropped != source_rec(&src, i - 1).dropped
				if mark_lost && .Found not_in r.flags {
					append(&lost_rc, sdl.FRect{x, timeline.y, 2, timeline.h})
				}
				if rerun_disagrees(&rerun, &src, i) {
					append(&diff_rc, sdl.FRect{x, timeline.y + timeline.h / 2, 2, timeline.h / 2})
				}
				if dropped {
					append(&drop_rc, sdl.FRect{x - 1, timeline.y, 3, timeline.h / 2})
				}
			}
			fill_rects(ren, lost_rc[:], RED)
			fill_rects(ren, diff_rc[:], TEAL)
			fill_rects(ren, drop_rc[:], AMBER)
			a := timeline.x + timeline.w * (view0 - t0) / tspan
			b := timeline.x + timeline.w * (view1 - t0) / tspan
			left := max(a, timeline.x)
			frame_rect(ren, {left, timeline.y - 2, max(2, min(b, timeline.x + timeline.w) - left), timeline.h + 4}, MUTED)
			cx := timeline.x + timeline.w * (source_t_ms(&src, idx) - t0) / tspan
			fill(ren, {cx - 1, timeline.y - 3, 3, timeline.h + 6}, TEXT)
		}
		play_label: string
		if live {
			play_label = paused ? "paused" : "live"
		} else {
			play_label = fmt.tprintf("%s %.2fx", paused ? "paused" : "playing", SPEEDS[speed_i])
		}
		text(ren, PAD, timeline.y + (timeline.h - line_h) / 2, paused ? MUTED : GREEN, play_label)

		pc_offset := Series {
			name  = "pc offset px",
			color = TEAL,
			kind  = .Pc,
			index = PC_OFFSET,
		}
		for s in 0 ..< shown {
			if n == 0 {
				break
			}
			k := plot_first + s
			se := &series[k]
			py := plots_y + f32(s) * (plot_h + PLOT_GAP)
			area := sdl.FRect{plots.x, py, plots.w, plot_h}
			with_pc := se.kind == .Fixed && se.index == int(Fixed_Series.Offset) && rerun.algo >= 0
			bk := b_on ? b_match[k] : -1
			ly: [3]Layer
			n_ly := 0
			ly[n_ly] = {samples_of(&src, &rerun, se), se.color}
			n_ly += 1
			if with_pc {
				ly[n_ly] = {samples_of(&src, &rerun, &pc_offset), TEAL}
				n_ly += 1
			}
			if bk >= 0 {
				ly[n_ly] = {samples_of(&keep.b, nil, &b_series[bk]), B_COLOR}
				ly[n_ly].s.shift = keep.b_shift
				n_ly += 1
			}
			lo, hi := draw_plot(ren, ly[:n_ly], area, view0, view1)

			pc_idle := se.kind == .Pc && rerun.algo < 0
			name_w: f32 = LABEL_W - 12
			if bk >= 0 {
				bv := b_idx >= 0 ? value_at(&keep.b, nil, &b_series[bk], b_idx) : math.nan_f32()
				val := format_value(bv)
				text_right(ren, PAD + LABEL_W - 12, py + 2, B_COLOR, val)
				name_w -= text_width(val) + 8
			}
			text(ren, PAD, py + 2, pc_idle ? FAINT : se.color, clip_chars(se.name, max(1, int(name_w / char_w))))
			text_right(ren, PAD + LABEL_W - 12, py + plot_h - line_h, TEXT, format_value(value_at(&src, &rerun, se, idx)))
			if with_pc {
				pv := format_value(series_value(&src, &rerun, idx, &pc_offset))
				text(ren, PAD, py + plot_h - line_h, TEAL, fmt.tprintf("pc %s", pv))
			}
			text(ren, area.x + 4, py + 1, FAINT, format_value(hi))
			text(ren, area.x + 4, py + plot_h - line_h, FAINT, format_value(lo))
		}
		if n > 0 && shown > 0 {
			tc := source_t_ms(&src, idx)
			if tc >= view0 && tc <= view1 {
				cx := plots.x + plots.w * (tc - view0) / (view1 - view0)
				line(ren, cx, plots_y, cx, plots_y + plots.h - PLOT_GAP, TEXT)
			}
			t_new := source_t_ms(&src, n - 1)
			left_label, right_label: string
			switch {
			case live:
				left_label = fmt.tprintf("%.1f s", (view0 - t_new) / 1000)
				right_label = view1 >= t_new ? "now" : fmt.tprintf("%.1f s", (view1 - t_new) / 1000)
			case src.time_is_rows:
				left_label = fmt.tprintf("row %.0f", view0)
				right_label = fmt.tprintf("row %.0f", view1)
			case:
				left_label = fmt.tprintf("%.0f ms", view0)
				right_label = fmt.tprintf("%.0f ms", view1)
			}
			text(ren, plots.x, plots_y + plots.h, FAINT, left_label)
			text_right(ren, plots.x + plots.w, plots_y + plots.h, FAINT, right_label)
			if n_series > shown {
				text(ren, PAD, plots_y + plots.h, FAINT, fmt.tprintf("%d-%d of %d", plot_first + 1, plot_first + shown, n_series))
			}
		}

		fill(ren, {sb_x, 0, SIDEBAR_W, OH}, SURFACE)
		line(ren, sb_x, 0, sb_x, OH, LINE)
		x := sb_x + PAD
		xr := OW - PAD
		max_chars := int((xr - x) / char_w)

		bar_h := line_h + 10
		fill(ren, {sb_x, 0, SIDEBAR_W, bar_h}, BAR)
		title(ren, x, 5, BAR_TEXT, "DRAGSTER")
		title(ren, x + title_width("DRAGSTER") + 10, 5, BAR_MUTED, live ? "LIVE" : "LOG")
		bar_right: string
		if live {
			bar_right = fmt.tprintf("%s  %.0f fps", paused ? "PAUSED" : "REC", fps)
		} else {
			bar_right = paused ? "PAUSED" : "PLAYING"
		}
		text_right(ren, xr, 5, BAR_TEXT, bar_right)
		y := bar_h + 10

		if live {
			y = run_menu_draw_box(&keep.menu.box_a, ren, x, xr, y + 4, "A", fmt.tprintf("live  %s", arg), TEXT, "", menu_open_for(&keep.menu, .A))
			keep.menu.box_b = {}
			streaming := strings.has_prefix(status, "streaming")
			text(ren, x, y, streaming ? TEXT : RED, clip_chars(status, max_chars))
			y += line_h
		} else {
			y = run_menu_draw_box(&keep.menu.box_a, ren, x, xr, y + 4, "A", base_name(src.path), TEXT, "", menu_open_for(&keep.menu, .A))
			if b_allowed {
				bb := keep.b_open ? base_name(keep.b_path) : "none  (B to compare)"
				shift_s := keep.b_open ? fmt.tprintf("%+.0f ms", keep.b_shift) : ""
				y = run_menu_draw_box(&keep.menu.box_b, ren, x, xr, y, "B", bb, keep.b_open ? B_COLOR : FAINT, shift_s, menu_open_for(&keep.menu, .B))
			} else {
				keep.menu.box_b = {}
			}
		}
		if rec != nil {
			pos: string
			if src.time_is_rows {
				pos = fmt.tprintf("%d / %d", idx + 1, n)
			} else {
				pos = fmt.tprintf("%d / %d   %.1f ms", idx + 1, n, source_t_ms(&src, idx))
			}
			row_kv(ren, x, xr, y, csv_only ? "row" : "record", TEXT, pos)
			y += line_h
		}
		y += 4

		{
			tw := (xr - x + 12) / f32(len(Tab))
			th := line_h + 8
			line(ren, sb_x, y + th, OW, y + th, LINE)
			for t in Tab {
				rc := sdl.FRect{x - 6 + tw * f32(t), y, tw, th}
				tab_rect[t] = rc
				on := keep.tab == t
				if on {
					fill(ren, {rc.x, rc.y, rc.w, rc.h + 1}, RAISED)
					fill(ren, {rc.x, rc.y, rc.w, 2}, AMBER)
				}
				label := fmt.tprintf("%d %s", int(t) + 1, TAB_NAMES[t])
				title(ren, rc.x + (rc.w - title_width(label)) / 2, rc.y + 5, on ? AMBER : FAINT, label)
			}
			y += th + 10
		}
		bottom := OH - PAD
		tab_detect := keep.tab == .Detect
		tab_camera := keep.tab == .Camera
		if tab_detect == false {
			menu.box = {}
		}
		if tab_camera == false {
			cam.drawn = false
		}

		if tab_detect && csv_only {
			text(ren, x, y, FAINT, "no frames: only metrics in this run")
			y += line_h
		} else if tab_detect {
			y = algo_menu_draw_box(&menu, ren, x, xr, y, algo_sel, live ? ORANGE : TEAL)
			if detect_on == false {
				text(ren, x, y, FAINT, "off  (D to switch on)")
				y += line_h
			} else if single == false {
				text(ren, x, y, FAINT, "              offset    head")
				y += line_h
				for a in 0 ..< n_algos {
					res := det[a].res
					off := res.found ? fmt.tprintf("%+.1f", res.offset_px) : "-"
					hd := res.found && math.is_nan(res.heading_deg) == false ? fmt.tprintf("%+.1f", res.heading_deg) : "-"
					l := fmt.tprintf("%-11s %8s %7s", algos()[a].name, off, hd)
					text(ren, x, y, res.found ? algo_color(a) : FAINT, l)
					y += line_h
				}
			} else if px != nil {
				d := &det[algo_sel]
				text(ren, x, y, live ? ORANGE : TEAL, live ? "line" : "pc")
				rx := x + text_width("robot  ")
				if d.res.found == false {
					text(ren, rx, y, RED, "no line found")
				} else {
					text(ren, rx, y, TEXT, format_result(d.res))
				}
				text_right(ren, xr, y, FAINT, fmt.tprintf("%.0f us", d.us))
				y += line_h
				if live == false {
					text(ren, x, y, ORANGE, "robot")
					if robot_res.found == false {
						text(ren, rx, y, RED, "no line found")
					} else {
						text(ren, rx, y, TEXT, format_result(robot_res))
					}
					if d.res.found && robot_res.found {
						d_off := d.res.offset_px - robot_res.offset_px
						d_hd := d.res.heading_deg - robot_res.heading_deg
						same := abs(d_off) < 0.05 && (abs(d_hd) < 0.05 || math.is_nan(d_hd))
						text_right(ren, xr, y, same ? GREEN : AMBER, same ? "same" : fmt.tprintf("%+.2f", d_off))
					}
					y += line_h
				}
			}
			if rerun.algo >= 0 && rerun.n > 0 {
				rr := &rerun
				running := rr.done < rr.n
				whole: string
				if running {
					whole = fmt.tprintf("%d / %d  %.0f%%", rr.done, rr.n, 100 * f64(rr.done) / f64(rr.n))
				} else {
					whole = fmt.tprintf("%d differ  max %.2f px", rr.disagree, rr.max_abs)
				}
				whole_c := running ? MUTED : rr.disagree > 0 ? AMBER : GREEN
				row_kv(ren, x, xr, y, "whole run", whole_c, whole)
				y += line_h
				lost := fmt.tprintf("  lost  robot %d  pc %d", rr.robot_lost, rr.pc_lost)
				avg := rr.both > 0 ? fmt.tprintf("avg %.2f px", rr.sum_abs / f64(rr.both)) : "-"
				row_kv(ren, x, xr, y, lost, TEXT, avg)
				y += line_h
			}
			y += 6
			if single {
				y = heading(ren, x, xr, y, "TUNING")
				tune_draw(&tune, ren, x, xr, y, int((bottom - line_h - y) / line_h))
				text(ren, x, bottom - line_h, FAINT, "Up/Down knob  - + change  X reset  P save")
			}
		}
		if tab_detect == false || csv_only || single == false {
			tune_draw(&tune, ren, x, xr, y, 0)
		}

		if tab_camera {
			if px != nil {
				y = heading(ren, x, xr, y, "FOCUS")
				row_kv(ren, x, xr, y, "sharpness  (R reset best)", TEXT, format_value(sharp))
				y += line_h
				bar := sdl.FRect{x, y + 2, xr - x, 8}
				fill(ren, bar, RAISED)
				if best > 0 {
					ratio := sharp / best
					fill(ren, {bar.x, bar.y, bar.w * ratio, bar.h}, ratio > 0.97 ? GREEN : AMBER)
				}
				y += 22
			}
			if px != nil && histo.total > 0 {
				y = heading(ren, x, xr, y, "HISTOGRAM")
				thr := -1
				if single {
					for &kb in knobs() {
						if string(kb.name) == "threshold" && line_knob_used_by(&kb, algos()[algo_sel].name) {
							thr = int(line_knob_get(cur, &kb))
						}
					}
				}
				histo_draw(ren, &histo, {x, y + 2, xr - x, 70}, thr)
				y += 76
				tx := x
				text(ren, tx, y, CYAN, "otsu")
				tx += text_width("otsu ")
				text(ren, tx, y, TEXT, fmt.tprintf("%d", histo.otsu))
				tx += text_width("000  ")
				if thr >= 0 {
					text(ren, tx, y, AMBER, "thr")
					text(ren, tx + text_width("thr "), y, TEXT, fmt.tprintf("%d", thr))
				}
				text_right(ren, xr, y, TEXT, fmt.tprintf("%d..%d avg %.0f", histo.min, histo.max, histo.mean))
				y += line_h
				row_kv(ren, x, xr, y, "clipped (0 or 255)", histo.sat > 0.01 ? AMBER : TEXT, fmt.tprintf("%.1f%%", 100 * histo.sat))
				y += line_h + 6
			}
			y = heading(ren, x, xr, y, "CAMERA CONTROL")
			switch {
			case live == false:
				text(ren, x, y, FAINT, "live only (O, first entry)")
				y += line_h
			case len(cam_err) > 0:
				text(ren, x, y, RED, clip_chars(cam_err, max_chars))
				y += line_h
				text(ren, x, y, FAINT, "reconnect the Teensy to try again")
				y += line_h
			case strings.has_prefix(status, "streaming"):
				y = cam_draw(&cam, ren, x, xr, y)
				text(ren, x, bottom - line_h, FAINT, "Up/Down  - + change  Bksp auto  P save")
			case:
				text(ren, x, y, FAINT, "no camera connected")
				y += line_h
			}
		}

		if keep.tab == .Run {
			if live {
				y = heading(ren, x, xr, y, "CAMERA")
				row_kv(ren, x, xr, y, "frame", TEXT, n > 0 ? fmt.tprintf("%d x %d   %.1f fps", W, H, fps) : "-")
				y += line_h
				dur: f32 = n > 1 ? (source_t_ms(&src, n - 1) - source_t_ms(&src, 0)) / 1000 : 0
				row_kv(ren, x, xr, y, "buffer", TEXT, fmt.tprintf("%d frames  %.1f s", n, dur))
				y += line_h
			} else {
				y = heading(ren, x, xr, y, "RUN")
				note := cstr(src.h.note[:])
				if len(note) > 0 {
					text(ren, x, y, MUTED, clip_chars(note, max_chars))
					y += line_h
				}
				dur := source_t_ms(&src, n - 1)
				frames: string
				if src.time_is_rows {
					frames = fmt.tprintf("%d", n)
				} else {
					per_s: f32 = dur > 0 ? f32(n - 1) * 1000 / dur : 0
					frames = fmt.tprintf("%d in %.2f s (%.0f/s)", n, dur / 1000, per_s)
				}
				row_kv(ren, x, xr, y, csv_only ? "rows" : "frames", TEXT, frames)
				y += line_h
				if csv_only == false {
					dropped := source_dropped(&src)
					row_kv(ren, x, xr, y, "dropped", dropped > 0 ? RED : TEXT, fmt.tprintf("%d", dropped))
					y += line_h
				}
				if src.csv.cols > 0 {
					row_kv(ren, x, xr, y, "metrics", TEXT, fmt.tprintf("%d from %s.csv", n_csv_series, base_name(src.csv_path)))
				} else {
					row_kv(ren, x, xr, y, "metrics", FAINT, "no CSV")
				}
				y += line_h
				if csv_only == false {
					algo_name := cstr(src.h.algo[:])
					row_kv(ren, x, xr, y, "robot algorithm", robot_algo < 0 ? RED : ORANGE, len(algo_name) > 0 ? algo_name : "?")
					y += line_h
					if robot_algo < 0 {
						text_right(ren, xr, y, RED, "not in this build")
						y += line_h
					}
				}
			}
			y += 6
			if rec != nil && csv_only == false {
				y = heading(ren, x, xr, y, "FRAME")
				if live == false {
					step: u32 = idx > 0 ? rec.frame_no - source_rec(&src, idx - 1).frame_no : 0
					row_kv(ren, x, xr, y, "camera frame", TEXT, fmt.tprintf("%d  (+%d)", rec.frame_no, step))
					y += line_h
				}
				row_kv(ren, x, xr, y, "loop", TEXT, fmt.tprintf("%.2f ms", f64(rec.loop_us) / 1000))
				y += line_h
				row_kv(ren, x, xr, y, "detect", TEXT, fmt.tprintf("%d us", rec.detect_us))
				y += line_h
				y += 6
			}
			if b_on {
				y = heading(ren, x, xr, y, "RUN B")
				b_note := cstr(keep.b.h.note[:])
				if len(b_note) > 0 {
					text(ren, x, y, MUTED, clip_chars(b_note, max_chars))
					y += line_h
				}
				bn := source_count(&keep.b)
				row_kv(ren, x, xr, y, "frames", TEXT, fmt.tprintf("%d in %.2f s", bn, source_t_ms(&keep.b, bn - 1) / 1000))
				y += line_h
				b_algo := cstr(keep.b.h.algo[:])
				row_kv(ren, x, xr, y, "robot algorithm", B_COLOR, len(b_algo) > 0 ? b_algo : "?")
				y += line_h
				switch {
				case b_idx < 0:
					row_kv(ren, x, xr, y, "now", FAINT, "-")
				case b_res.found == false:
					row_kv(ren, x, xr, y, "now", RED, "no line found")
				case:
					row_kv(ren, x, xr, y, "now", TEXT, format_result(b_res))
				}
				y += line_h
				row_kv(ren, x, xr, y, "shift", TEXT, fmt.tprintf("%+.0f ms  (J K)", keep.b_shift))
				y += line_h
			}
		}

		if keep.tab == .Keys {
			kx := x + char_w * 14
			for kh in KEY_HELP {
				if y >= bottom - line_h {
					break
				}
				text(ren, x, y, AMBER, kh[0])
				text(ren, kx, y, MUTED, kh[1])
				y += line_h
			}
		}

		algo_menu_draw_list(&menu, ren, x, xr, algo_sel)
		run_menu_draw_list(&keep.menu, ren, x, xr, OH - PAD, live ? "" : src.path, keep.b_path, keep.live_port)
		if exp.on {
			if export_frame(&exp, ren) == false {
				exp.failed = true
			}
			exp.cur += 1
			if exp.failed || exp.cur > exp.last || exp.cur >= n {
				export_finish(&exp, false)
				set_title(win, win_title)
			} else {
				set_title(win, fmt.tprintf("oview - exporting %d / %d  (Esc stops)", exp.cur - exp.first, exp.last - exp.first + 1))
			}
		}
		frame_t1 := sdl.GetTicksNS()
		sdl.RenderPresent(ren)
		stats_add(&stats, frame_t1 - frame_t0, sdl.GetTicksNS() - frame_t1)
		free_all(context.temp_allocator)
	}
	return
}

main :: proc() {
	if sdl.Init({.VIDEO}) == false {
		fmt.eprintln("SDL_Init:", sdl.GetError())
		os.exit(1)
	}
	defer sdl.Quit()

	window: ^sdl.Window
	renderer: ^sdl.Renderer
	if sdl.CreateWindowAndRenderer("oview", 1280, 860, {.RESIZABLE}, &window, &renderer) == false {
		fmt.eprintln("SDL_CreateWindowAndRenderer:", sdl.GetError())
		os.exit(1)
	}
	defer sdl.DestroyWindow(window)
	defer sdl.DestroyRenderer(renderer)
	sdl.SetRenderVSync(renderer, 1)
	_ = sdl.StartTextInput(window)
	sdl.SetRenderDrawBlendMode(renderer, sdl.BLENDMODE_BLEND)
	ui_init(renderer)
	defer ui_quit()

	keep := Keep {
		detect_on   = true,
		tab         = .Detect,
		b_shown_seq = NO_SEQ,
	}
	defer keep_close(&keep)
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)

	first := len(os.args) > 1 ? os.args[1] : "/dev/ttyACM0"
	keep.live_port = os.is_file(first) ? "/dev/ttyACM0" : first

	path := strings.clone(first)
	prev := ""
	defer delete(path)
	defer delete(prev)
	csv_arg := len(os.args) > 2 ? os.args[2] : ""
	for {
		r, next := session(window, renderer, path, csv_arg, &keep)
		csv_arg = ""
		switch r {
		case .Quit:
			return
		case .Error:
			if len(prev) == 0 {
				os.exit(1)
			}
			delete(path)
			path = prev
			prev = ""
		case .Next:
			delete(prev)
			prev = path
			path = len(next) > 0 ? next : strings.clone(keep.live_port)
		}
	}
}
