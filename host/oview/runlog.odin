package main

import "core:math"

LINE_DEBUG_MAX :: 64 // linedet.h

RUNLOG_MAGIC :: 0x474C5244 // "DRLG" in the file
RUNLOG_RECORD_MAGIC :: 0x4D415246 // "FRAM" in the file
RUNLOG_VERSION :: 1

RUNLOG_SECTOR :: 512
RUNLOG_HEADER_BYTES :: 4096
RUNLOG_TELEMETRY_BYTES :: 512

RUNLOG_MAX_CHANNELS :: 16
RUNLOG_NAME_LEN :: 16 // including the terminating 0
RUNLOG_MAX_POINTS :: LINE_DEBUG_MAX
RUNLOG_POINT_SCALE :: 16.0 // debug points stored in 1/16 px

Record_Flag :: enum u32 {
	Pixels, // bit 0: pixels in this record are valid
	Found,  // bit 1: the detection found a line
}
Record_Flags :: bit_set[Record_Flag;u32]

Header :: struct {
	magic:           u32,
	version:         u32,
	header_bytes:    u32,
	telemetry_bytes: u32,
	record_bytes:    u32,
	pixel_bytes:     u32,
	width, height:   u16,
	record_count:    u32,
	start_ms:        u32,
	params_bytes:    u32,
	channel_count:   u32,
	algo:            [RUNLOG_NAME_LEN]u8,
	note:            [64]u8,
	channel:         [RUNLOG_MAX_CHANNELS][RUNLOG_NAME_LEN]u8,
	params:          Line_Params,
	run_id:          u32,
}

Record :: struct {
	magic:       u32,
	seq:         u32,
	t_us:        u32,
	frame_no:    u32,
	dropped:     u32,
	detect_us:   u32,
	loop_us:     u32,
	flags:       Record_Flags,
	offset_px:   f32,
	heading_deg: f32,
	confidence:  f32,
	n_points:    u16,
	run_tag:     u16,
	channel:     [RUNLOG_MAX_CHANNELS]f32,
	px:          [RUNLOG_MAX_POINTS]i16,
	py:          [RUNLOG_MAX_POINTS]i16,
}

#assert(size_of(Header) <= RUNLOG_HEADER_BYTES)
#assert(size_of(Record) <= RUNLOG_TELEMETRY_BYTES)
#assert(offset_of(Header, record_count) == 28)
#assert(offset_of(Header, algo) == 44)
#assert(offset_of(Header, params) == 380)
#assert(offset_of(Header, run_id) == 380 + size_of(Line_Params))
#assert(offset_of(Record, offset_px) == 32)
#assert(offset_of(Record, channel) == 48)
#assert(offset_of(Record, px) == 112)
#assert(size_of(Record) == 368)

record_bytes :: proc(pixel_bytes: u32) -> u32 {
	n: u32 = RUNLOG_TELEMETRY_BYTES + pixel_bytes
	return (n + RUNLOG_SECTOR - 1) / RUNLOG_SECTOR * RUNLOG_SECTOR
}

record_offset :: proc(h: Header, i: u32) -> u64 {
	return u64(h.header_bytes) + u64(i) * u64(h.record_bytes)
}

set_detection :: proc(r: ^Record, res: Line_Result, dbg: Line_Debug) {
	r.offset_px = res.offset_px
	r.heading_deg = res.heading_deg
	r.confidence = res.confidence

	if res.found {
		r.flags += {.Found}
	} else {
		r.flags -= {.Found}
	}

	n := min(int(dbg.n), RUNLOG_MAX_POINTS)
	for i in 0 ..< n {
		r.px[i] = i16(math.round(dbg.x[i] * RUNLOG_POINT_SCALE))
		r.py[i] = i16(math.round(dbg.y[i] * RUNLOG_POINT_SCALE))
	}
	r.n_points = u16(n)
}

get_detection :: proc(r: ^Record, res: ^Line_Result, dbg: ^Line_Debug) {
	res.found = .Found in r.flags
	res.offset_px = r.offset_px
	res.heading_deg = r.heading_deg
	res.confidence = r.confidence

	n := min(r.n_points, RUNLOG_MAX_POINTS)
	dbg.n = u8(n)
	for i in 0 ..< n {
		dbg.x[i] = f32(r.px[i]) / RUNLOG_POINT_SCALE
		dbg.y[i] = f32(r.py[i]) / RUNLOG_POINT_SCALE
	}
}
