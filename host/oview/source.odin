package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"

Source :: struct {
	live:         bool,
	path:         string,
	h:            Header,
	f:            ^os.File,
	scratch:      []u8,
	scratch_of:   int,
	recs:         []Record,
	t_ms:         []f32,
	ring_px:      []u8,
	cap:          int,
	head:         int,
	n:            int,
	t0_us:        u32,
	next_seq:     u32,
	csv:          Csv,
	csv_path:     string,
	csv_row:      []int,
	csv_t_ms:     []f32,
	csv_timed:    bool,
	csv_only:     bool,
	time_is_rows: bool,
}

cstr :: proc(b: []u8) -> string {
	return strings.truncate_to_byte(string(b), 0)
}

set_name :: proc(dst: []u8, s: string) {
	mem.zero_slice(dst)
	copy(dst[:len(dst) - 1], s)
}

source_open_log :: proc(s: ^Source, path: string) -> (ok: bool) {
	s^ = {}
	s.path = path
	s.scratch_of = -1
	s.csv.key_col = -1
	f, err := os.open(path)
	if err != nil {
		fmt.eprintln(path, err)
		return false
	}
	s.f = f
	h := &s.h

	n, read_err := os.read_at(f, mem.ptr_to_bytes(h), 0)
	if read_err != nil || n != size_of(Header) {
		fmt.eprintln(path, "too short for a run log")
		return false
	}
	if h.magic != RUNLOG_MAGIC {
		fmt.eprintln(path, "not a run log (bad magic)")
		return false
	}
	if h.version != RUNLOG_VERSION {
		fmt.eprintfln("%s: log version %d, this viewer reads %d", path, h.version, RUNLOG_VERSION)
		return false
	}
	if h.header_bytes < size_of(Header) ||
	   h.telemetry_bytes < size_of(Record) ||
	   h.record_bytes < h.telemetry_bytes + h.pixel_bytes ||
	   (h.pixel_bytes != 0 && h.pixel_bytes != u32(h.width) * u32(h.height)) {
		fmt.eprintln(path, "inconsistent sizes in the header")
		return false
	}
	if h.params_bytes != size_of(Line_Params) {
		fmt.eprintfln(
			"%s: warning: Line_Params is %d bytes in the log, %d here (firmware and PC built from different linedet.h?)",
			path,
			h.params_bytes,
			size_of(Line_Params),
		)
	}
	h.algo[RUNLOG_NAME_LEN - 1] = 0
	h.note[len(h.note) - 1] = 0
	h.channel_count = min(h.channel_count, RUNLOG_MAX_CHANNELS)
	for ci in 0 ..< h.channel_count {
		h.channel[ci][RUNLOG_NAME_LEN - 1] = 0
	}

	size, size_err := os.file_size(f)
	if size_err != nil {
		fmt.eprintln(path, size_err)
		return false
	}
	max_n := size > i64(h.header_bytes) ? (size - i64(h.header_bytes)) / i64(h.record_bytes) : 0
	if h.record_count != 0 {
		max_n = min(max_n, i64(h.record_count))
	}
	if max_n == 0 {
		fmt.eprintln(path, "no records")
		return false
	}

	s.recs = make([]Record, max_n)
	s.t_ms = make([]f32, max_n)
	s.scratch = make([]u8, max(h.pixel_bytes, 1))

	for i in 0 ..< u32(max_n) {
		r := &s.recs[i]
		got, e := os.read_at(f, mem.ptr_to_bytes(r), i64(record_offset(s.h, i)))
		if e != nil || got != size_of(Record) || r.magic != RUNLOG_RECORD_MAGIC || r.seq != i || r.run_tag != u16(h.run_id & 0xFFFF) {
			break
		}
		s.n += 1
	}
	if s.n == 0 {
		fmt.eprintln(path, "first record is not valid")
		return false
	}
	if i64(s.n) < max_n {
		fmt.eprintfln("%s: %d valid records (of %d expected)", path, s.n, max_n)
	}
	s.t0_us = s.recs[0].t_us
	for i in 0 ..< s.n {
		s.t_ms[i] = f32(s.recs[i].t_us - s.t0_us) / 1000
	}
	return true
}

@(private = "file")
nearest_row :: proc(c: ^Csv, j: ^int, t, max_diff: f64) -> int {
	for j^ + 1 < c.rows && (math.is_nan(c.key[j^ + 1]) || c.key[j^ + 1] <= t) {
		j^ += 1
	}
	best := -1
	for k := j^; k <= j^ + 1 && k < c.rows; k += 1 {
		if math.is_nan(c.key[k]) == false && (best < 0 || abs(c.key[k] - t) < abs(c.key[best] - t)) {
			best = k
		}
	}
	return best >= 0 && abs(c.key[best] - t) <= max_diff ? best : -1
}

source_attach_csv :: proc(s: ^Source, path: string) -> (ok: bool) {
	c: Csv
	if csv_load(&c, path) == false {
		return false
	}
	row_of := make([]int, max(s.n, 1))
	matched, j := 0, 0
	for i in 0 ..< s.n {
		r := &s.recs[i]
		row := -1
		switch c.key_kind {
		case .Seq:
			if i < c.rows && c.key[i] == f64(r.seq) {
				row = i
			} else {
				for k in 0 ..< c.rows {
					if c.key[k] == f64(r.seq) {
						row = k
						break
					}
				}
			}
		case .Us:
			row = nearest_row(&c, &j, f64(r.t_us), 50000)
		case .Ms:
			row = nearest_row(&c, &j, f64(r.t_us) / 1000, 50)
		case .None:
			row = i < c.rows ? i : -1
		}
		row_of[i] = row
		if row >= 0 {
			matched += 1
		}
	}
	t_ms: []f32
	if c.key_kind == .Us || c.key_kind == .Ms {
		t_ms = make([]f32, max(c.rows, 1))
		t0 := c.key_kind == .Us ? f64(s.t0_us) : f64(s.t0_us) / 1000
		to_ms := c.key_kind == .Us ? 1.0 / 1000.0 : 1.0
		for k in 0 ..< c.rows {
			t_ms[k] = f32((c.key[k] - t0) * to_ms)
		}
	}
	csv_free(&s.csv)
	delete(s.csv_row)
	delete(s.csv_t_ms)
	s.csv = c
	s.csv_row = row_of
	s.csv_t_ms = t_ms
	s.csv_timed = t_ms != nil
	s.csv_path = path
	how := [Csv_Key]string {
		.None = "row number",
		.Seq  = "seq",
		.Us   = "t_us",
		.Ms   = "t_ms",
	}
	fmt.printfln(
		"%s: %d metrics, %d of %d frames matched by %s",
		path,
		c.cols - (c.key_col >= 0 ? 1 : 0),
		matched,
		s.n,
		how[c.key_kind],
	)
	return true
}

source_open_csv :: proc(s: ^Source, path: string) -> (ok: bool) {
	s^ = {}
	s.path = path
	s.scratch_of = -1
	s.csv_only = true
	if csv_load(&s.csv, path) == false {
		return false
	}
	s.csv_path = path
	c := &s.csv
	if c.rows == 0 {
		fmt.eprintln(path, "no rows")
		return false
	}
	s.recs = make([]Record, c.rows)
	s.t_ms = make([]f32, c.rows)
	s.csv_row = make([]int, c.rows)
	timed := c.key_kind == .Us || c.key_kind == .Ms
	s.time_is_rows = timed == false
	k0 := timed ? c.key[0] : 0
	for i in 0 ..< c.rows {
		r := &s.recs[i]
		r.magic = RUNLOG_RECORD_MAGIC
		r.seq = u32(i)
		ms := f64(i)
		if timed && math.is_nan(c.key[i]) == false {
			ms = (c.key[i] - k0) / (c.key_kind == .Us ? 1000 : 1)
		}
		s.t_ms[i] = f32(ms)
		r.t_us = u32(ms * 1000)
		s.csv_row[i] = i
	}
	s.n = c.rows
	fmt.printfln("%s: %d metrics, %d rows (no frames)", path, c.cols - (c.key_col >= 0 ? 1 : 0), c.rows)
	return true
}

source_csv_row_at :: proc(s: ^Source, t: f32) -> int {
	if s.csv_timed == false || s.csv.rows == 0 || t < s.csv_t_ms[0] {
		return -1
	}
	lo, hi := 0, s.csv.rows - 1
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if s.csv_t_ms[mid] <= t {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return lo
}

source_csv_value :: proc(s: ^Source, i, col: int) -> f32 {
	if s.csv_row == nil || i < 0 || i >= s.n {
		return math.nan_f32()
	}
	return csv_get(&s.csv, s.csv_row[i], col)
}

source_init_live :: proc(s: ^Source, cap: int) {
	s^ = {}
	s.live = true
	s.cap = cap
	s.scratch_of = -1
	s.path = "live"
	s.csv.key_col = -1
}

@(private = "file")
live_alloc :: proc(s: ^Source, w, h: int) {
	delete(s.recs)
	delete(s.t_ms)
	delete(s.ring_px)
	s.recs = make([]Record, s.cap)
	s.t_ms = make([]f32, s.cap)
	s.ring_px = make([]u8, s.cap * w * h)
	s.n = 0
	s.head = 0

	hd := &s.h
	hd^ = {}
	hd.magic = RUNLOG_MAGIC
	hd.version = RUNLOG_VERSION
	hd.header_bytes = RUNLOG_HEADER_BYTES
	hd.telemetry_bytes = RUNLOG_TELEMETRY_BYTES
	hd.pixel_bytes = u32(w * h)
	hd.record_bytes = record_bytes(hd.pixel_bytes)
	hd.width = u16(w)
	hd.height = u16(h)
	hd.params_bytes = size_of(Line_Params)
}

source_push :: proc(s: ^Source, px: []u8, w, h: int, rec: Record) {
	if s.ring_px == nil || w != int(s.h.width) || h != int(s.h.height) {
		keep_ch := s.h.channel_count
		names := s.h.channel
		live_alloc(s, w, h)
		s.h.channel_count = keep_ch
		s.h.channel = names
		s.t0_us = rec.t_us
	}

	slot: int
	if s.n < s.cap {
		slot = (s.head + s.n) % s.cap
		s.n += 1
	} else {
		slot = s.head
		s.head = (s.head + 1) % s.cap
	}
	if slot == s.scratch_of {
		s.scratch_of = -1
	}

	s.recs[slot] = rec
	s.recs[slot].magic = RUNLOG_RECORD_MAGIC
	s.recs[slot].seq = s.next_seq
	s.next_seq += 1
	s.t_ms[slot] = f32(rec.t_us - s.t0_us) / 1000
	pb := int(s.h.pixel_bytes)
	copy(s.ring_px[slot * pb:(slot + 1) * pb], px[:pb])
}

@(private = "file")
slot_of :: proc(s: ^Source, i: int) -> int {
	return s.live ? (s.head + i) % s.cap : i
}

source_count :: proc(s: ^Source) -> int {
	return s.n
}

source_rec :: proc(s: ^Source, i: int) -> ^Record {
	return &s.recs[slot_of(s, i)]
}

source_t_ms :: proc(s: ^Source, i: int) -> f32 {
	return s.t_ms[slot_of(s, i)]
}

source_seq :: proc(s: ^Source, i: int) -> u32 {
	return source_rec(s, i).seq
}

source_find_seq :: proc(s: ^Source, seq: u32) -> int {
	if s.n == 0 {
		return 0
	}
	first := source_seq(s, 0)
	if seq < first {
		return 0
	}
	i := seq - first
	return i >= u32(s.n) ? s.n - 1 : int(i)
}

source_index_at :: proc(s: ^Source, t: f32) -> int {
	if s.n == 0 {
		return 0
	}
	lo, hi := 0, s.n - 1
	if t <= source_t_ms(s, 0) {
		return 0
	}
	if t >= source_t_ms(s, hi) {
		return hi
	}
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if source_t_ms(s, mid) <= t {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return lo
}

@(private = "file")
pixels_at :: proc(s: ^Source, i: int) -> i64 {
	return i64(record_offset(s.h, u32(i))) + i64(s.h.telemetry_bytes)
}

source_pixels :: proc(s: ^Source, i: int) -> []u8 {
	pb := int(s.h.pixel_bytes)
	if i < 0 || i >= s.n || pb == 0 {
		return nil
	}
	slot := slot_of(s, i)
	if .Pixels not_in s.recs[slot].flags {
		return nil
	}
	if s.live {
		return s.ring_px[slot * pb:(slot + 1) * pb]
	}
	if s.scratch_of != i {
		n, err := os.read_at(s.f, s.scratch[:pb], pixels_at(s, i))
		if err != nil || n != pb {
			s.scratch_of = -1
			return nil
		}
		s.scratch_of = i
	}
	return s.scratch[:pb]
}

source_read_pixels :: proc(s: ^Source, i: int, buf: []u8) -> bool {
	pb := int(s.h.pixel_bytes)
	if i < 0 || i >= s.n || pb == 0 {
		return false
	}
	slot := slot_of(s, i)
	if .Pixels not_in s.recs[slot].flags {
		return false
	}
	if s.live {
		copy(buf[:pb], s.ring_px[slot * pb:(slot + 1) * pb])
		return true
	}
	if s.scratch_of == i {
		copy(buf[:pb], s.scratch[:pb])
		return true
	}
	n, err := os.read_at(s.f, buf[:pb], pixels_at(s, i))
	return err == nil && n == pb
}

source_dropped :: proc(s: ^Source) -> u32 {
	if s.n == 0 {
		return 0
	}
	return source_rec(s, s.n - 1).dropped - source_rec(s, 0).dropped
}

source_save :: proc(
	s: ^Source,
	path: string,
	first, last: int,
	algo: Maybe(string),
	params: Maybe(Line_Params),
	note: string,
) -> (
	ok: bool,
) {
	if s.n == 0 || first < 0 || last >= s.n || first > last {
		return false
	}
	f, err := os.create(path)
	if err != nil {
		fmt.eprintln(path, err)
		return false
	}
	defer os.close(f)

	block: [RUNLOG_HEADER_BYTES]u8
	hd := (^Header)(&block[0])
	hd^ = s.h
	hd.record_count = u32(last - first + 1)
	if a, has := algo.?; has {
		set_name(hd.algo[:], a)
	}
	if p, has := params.?; has {
		hd.params = p
	}
	set_name(hd.note[:], note)
	_, err = os.write(f, block[:])

	rec_buf := make([]u8, hd.record_bytes)
	defer delete(rec_buf)
	for i := first; err == nil && i <= last; i += 1 {
		mem.zero_slice(rec_buf)
		r := (^Record)(raw_data(rec_buf))
		r^ = source_rec(s, i)^
		r.seq = u32(i - first)
		px := source_pixels(s, i)
		if px != nil {
			copy(rec_buf[hd.telemetry_bytes:], px)
		} else {
			r.flags -= {.Pixels}
		}
		_, err = os.write(f, rec_buf)
	}
	if err != nil {
		fmt.eprintln(path, err)
		return false
	}
	return true
}

source_close :: proc(s: ^Source) {
	csv_free(&s.csv)
	delete(s.csv_row)
	delete(s.csv_t_ms)
	if s.f != nil {
		os.close(s.f)
	}
	delete(s.recs)
	delete(s.t_ms)
	delete(s.ring_px)
	delete(s.scratch)
	s^ = {}
}
