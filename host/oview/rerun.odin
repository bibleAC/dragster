package main

import "core:math"
import sdl "vendor:sdl3"

RERUN_DIFF_PX :: 0.5

Rerun_State :: enum u8 {
	Todo,
	None,
	Lost,
	Found,
}

Rerun :: struct {
	algo:       int,
	params:     Line_Params,
	n, done:    int,
	state:      []Rerun_State,
	off:        []f32,
	buf:        []u8,
	robot_lost: int,
	pc_lost:    int,
	disagree:   int,
	both:       int,
	sum_abs:    f64,
	max_abs:    f32,
	max_at:     int,
}

rerun_free :: proc(rr: ^Rerun) {
	delete(rr.state)
	delete(rr.off)
	delete(rr.buf)
	rr^ = {}
	rr.algo = -1
}

rerun_set :: proc(rr: ^Rerun, src: ^Source, algo: int, p: ^Line_Params) {
	n := source_count(src)
	if algo == rr.algo && n == rr.n && (algo < 0 || p^ == rr.params) {
		return
	}
	if rr.n != n || rr.state == nil {
		rerun_free(rr)
		rr.state = make([]Rerun_State, n + 1)
		rr.off = make([]f32, n + 1)
		rr.buf = make([]u8, src.h.pixel_bytes + 1)
		rr.n = n
	}
	rr.algo = algo
	if p != nil {
		rr.params = p^
	}
	rr.done = 0
	for i in 0 ..< n {
		rr.state[i] = .Todo
		rr.off[i] = math.nan_f32()
	}
	rr.robot_lost = 0
	rr.pc_lost = 0
	rr.disagree = 0
	rr.both = 0
	rr.sum_abs = 0
	rr.max_abs = 0
	rr.max_at = -1
}

rerun_step :: proc(rr: ^Rerun, src: ^Source, budget_ns: u64) {
	if rr.algo < 0 || rr.done >= rr.n {
		return
	}
	a := algos()[rr.algo]
	w, h := i32(src.h.width), i32(src.h.height)
	t0 := sdl.GetTicksNS()
	for rr.done < rr.n && sdl.GetTicksNS() - t0 < budget_ns {
		i := rr.done
		rr.done += 1
		if source_read_pixels(src, i, rr.buf) == false {
			rr.state[i] = .None
			continue
		}
		res: Line_Result
		a.fn(raw_data(rr.buf), w, h, &rr.params, &res, nil)
		rr.state[i] = res.found ? .Found : .Lost
		if res.found {
			rr.off[i] = res.offset_px
		}

		r := source_rec(src, i)
		robot := .Found in r.flags
		if robot == false {
			rr.robot_lost += 1
		}
		if res.found == false {
			rr.pc_lost += 1
		}
		if robot && res.found {
			d := abs(res.offset_px - r.offset_px)
			rr.both += 1
			rr.sum_abs += f64(d)
			if d > rr.max_abs || rr.max_at < 0 {
				rr.max_abs = d
				rr.max_at = i
			}
			if d > RERUN_DIFF_PX {
				rr.disagree += 1
			}
		} else if robot != res.found {
			rr.disagree += 1
		}
	}
}

rerun_diff :: proc(rr: ^Rerun, src: ^Source, i: int) -> f32 {
	if rr.algo < 0 || i >= rr.n || rr.state[i] != .Found {
		return math.nan_f32()
	}
	r := source_rec(src, i)
	return .Found in r.flags ? rr.off[i] - r.offset_px : math.nan_f32()
}

rerun_disagrees :: proc(rr: ^Rerun, src: ^Source, i: int) -> bool {
	if rr.algo < 0 || i >= rr.n || rr.state[i] == .Todo || rr.state[i] == .None {
		return false
	}
	robot := .Found in source_rec(src, i).flags
	pc := rr.state[i] == .Found
	if robot != pc {
		return true
	}
	return pc && abs(rerun_diff(rr, src, i)) > RERUN_DIFF_PX
}
