package cdet

/*
#cgo CFLAGS: -I${SRCDIR}/../../../lib/runlog
#include <string.h>
#include "runlog.h"
*/
import "C"

import (
	"errors"
	"fmt"
	"math"
	"unsafe"
)

// Run log layout (lib/runlog/runlog.h): a header, then one record per logged
// frame. The C structs are the format; Go only copies bytes in and out of them.
const (
	HeaderBytes    = C.RUNLOG_HEADER_BYTES
	TelemetryBytes = C.RUNLOG_TELEMETRY_BYTES
)

// Header describes a run log.
type Header struct {
	Width, Height  int
	PixelBytes     int // width*height, 0 if no frames were logged
	RecordBytes    int
	HeaderBytes    int
	TelemetryBytes int // pixels start this far into a record
	RecordCount    int // 0 = unknown (the run did not close cleanly)
	StartMs        uint32
	Algo, Note     string
	Channels       []string // names of the per-record float channels
	RunID          uint32
	Params         Params
	ParamsMatch    bool // false: the log was written by a different linedet.h
}

// Record is one record's telemetry (not its pixels).
type Record struct {
	Seq, TUs, FrameNo, Dropped uint32
	DetectUs, LoopUs           uint32
	HasPixels                  bool
	RunTag                     uint16
	Det                        Result    // the detection the robot stored
	Channels                   []float32 // values of Header.Channels
}

var ErrNotLog = errors.New("not a run log")

// ParseHeader reads a header from the first HeaderBytes of a log.
func ParseHeader(b []byte) (Header, error) {
	if len(b) < HeaderBytes {
		return Header{}, fmt.Errorf("%w: %d bytes, header needs %d", ErrNotLog, len(b), HeaderBytes)
	}
	var h C.runlog_header_t
	C.memcpy(unsafe.Pointer(&h), unsafe.Pointer(&b[0]), C.sizeof_runlog_header_t)
	if h.magic != C.RUNLOG_MAGIC {
		return Header{}, fmt.Errorf("%w (bad magic)", ErrNotLog)
	}
	if h.version != C.RUNLOG_VERSION {
		return Header{}, fmt.Errorf("log version %d, this viewer reads %d", h.version, C.RUNLOG_VERSION)
	}
	hd := Header{
		Width:          int(h.width),
		Height:         int(h.height),
		PixelBytes:     int(h.pixel_bytes),
		RecordBytes:    int(h.record_bytes),
		HeaderBytes:    int(h.header_bytes),
		TelemetryBytes: int(h.telemetry_bytes),
		RecordCount:    int(h.record_count),
		StartMs:        uint32(h.start_ms),
		Algo:           cstr(h.algo[:]),
		Note:           cstr(h.note[:]),
		RunID:          uint32(h.run_id),
		Params:         Params{c: h.params},
		ParamsMatch:    h.params_bytes == C.sizeof_line_params_t,
	}
	if hd.HeaderBytes < C.sizeof_runlog_header_t || hd.TelemetryBytes < C.sizeof_runlog_record_t ||
		hd.RecordBytes < hd.TelemetryBytes+hd.PixelBytes ||
		(hd.PixelBytes != 0 && hd.PixelBytes != hd.Width*hd.Height) {
		return Header{}, errors.New("inconsistent sizes in the log header")
	}
	n := min(int(h.channel_count), C.RUNLOG_MAX_CHANNELS)
	for i := range n {
		hd.Channels = append(hd.Channels, cstr(h.channel[i][:]))
	}
	return hd, nil
}

// RecordOffset is where record i starts in the file.
func (h *Header) RecordOffset(i int) int64 {
	return int64(h.HeaderBytes) + int64(i)*int64(h.RecordBytes)
}

// ParseRecord reads a record's telemetry block. ok is false if the block was
// never written (bad magic) or belongs to an older run (run tag mismatch).
func ParseRecord(h *Header, b []byte) (r Record, ok bool) {
	if len(b) < C.sizeof_runlog_record_t {
		return Record{}, false
	}
	var cr C.runlog_record_t
	C.memcpy(unsafe.Pointer(&cr), unsafe.Pointer(&b[0]), C.sizeof_runlog_record_t)
	if cr.magic != C.RUNLOG_RECORD_MAGIC || uint16(cr.run_tag) != uint16(h.RunID&0xFFFF) {
		return Record{}, false
	}
	var res C.line_result_t
	var dbg C.line_debug_t
	C.runlog_get_detection(&cr, &res, &dbg)
	r = Record{
		Seq:       uint32(cr.seq),
		TUs:       uint32(cr.t_us),
		FrameNo:   uint32(cr.frame_no),
		Dropped:   uint32(cr.dropped),
		DetectUs:  uint32(cr.detect_us),
		LoopUs:    uint32(cr.loop_us),
		HasPixels: cr.flags&C.RUNLOG_F_PIXELS != 0,
		RunTag:    uint16(cr.run_tag),
		Det:       goResult(&res, &dbg),
	}
	for i := range len(h.Channels) {
		r.Channels = append(r.Channels, float32(cr.channel[i]))
	}
	return r, true
}

// EncodeHeader builds a HeaderBytes block (for saving a log from the viewer).
func EncodeHeader(hd *Header) []byte {
	var h C.runlog_header_t
	h.magic = C.RUNLOG_MAGIC
	h.version = C.RUNLOG_VERSION
	h.header_bytes = C.RUNLOG_HEADER_BYTES
	h.telemetry_bytes = C.RUNLOG_TELEMETRY_BYTES
	pixelBytes := hd.PixelBytes
	if pixelBytes == 0 {
		pixelBytes = hd.Width * hd.Height
	}
	h.pixel_bytes = C.uint32_t(pixelBytes)
	h.record_bytes = C.runlog_record_bytes(h.pixel_bytes)
	h.width = C.uint16_t(hd.Width)
	h.height = C.uint16_t(hd.Height)
	h.record_count = C.uint32_t(hd.RecordCount)
	h.start_ms = C.uint32_t(hd.StartMs)
	h.params_bytes = C.sizeof_line_params_t
	h.params = hd.Params.c
	h.run_id = C.uint32_t(hd.RunID)
	setCstr(h.algo[:], hd.Algo)
	setCstr(h.note[:], hd.Note)
	n := min(len(hd.Channels), C.RUNLOG_MAX_CHANNELS)
	h.channel_count = C.uint32_t(n)
	for i := range n {
		setCstr(h.channel[i][:], hd.Channels[i])
	}
	b := make([]byte, HeaderBytes)
	C.memcpy(unsafe.Pointer(&b[0]), unsafe.Pointer(&h), C.sizeof_runlog_header_t)
	return b
}

// EncodeRecord builds a TelemetryBytes block for record r of the run hd.
func EncodeRecord(hd *Header, r *Record) []byte {
	var cr C.runlog_record_t
	cr.magic = C.RUNLOG_RECORD_MAGIC
	cr.seq = C.uint32_t(r.Seq)
	cr.t_us = C.uint32_t(r.TUs)
	cr.frame_no = C.uint32_t(r.FrameNo)
	cr.dropped = C.uint32_t(r.Dropped)
	cr.detect_us = C.uint32_t(r.DetectUs)
	cr.loop_us = C.uint32_t(r.LoopUs)
	cr.run_tag = C.uint16_t(hd.RunID & 0xFFFF)
	if r.HasPixels {
		cr.flags |= C.RUNLOG_F_PIXELS
	}
	res, dbg := cResult(&r.Det)
	C.runlog_set_detection(&cr, &res, &dbg)
	for i := range min(len(r.Channels), C.RUNLOG_MAX_CHANNELS) {
		cr.channel[i] = C.float(r.Channels[i])
	}
	b := make([]byte, TelemetryBytes)
	C.memcpy(unsafe.Pointer(&b[0]), unsafe.Pointer(&cr), C.sizeof_runlog_record_t)
	return b
}

// RecordBytes is the size of one record holding pixelBytes of pixels.
func RecordBytes(pixelBytes int) int {
	return int(C.runlog_record_bytes(C.uint32_t(pixelBytes)))
}

func cResult(r *Result) (C.line_result_t, C.line_debug_t) {
	var res C.line_result_t
	var dbg C.line_debug_t
	res.found = C.bool(r.Found)
	res.offset_px = C.float(r.Offset)
	res.heading_deg = C.float(r.Heading)
	res.confidence = C.float(r.Confidence)
	n := min(len(r.Debug), C.LINE_DEBUG_MAX)
	dbg.n = C.uint8_t(n)
	for i := range n {
		dbg.x[i] = C.float(r.Debug[i].X)
		dbg.y[i] = C.float(r.Debug[i].Y)
	}
	return res, dbg
}

func goResult(res *C.line_result_t, dbg *C.line_debug_t) Result {
	r := Result{
		Found:      bool(res.found),
		Offset:     float32(res.offset_px),
		Heading:    float32(res.heading_deg),
		Confidence: float32(res.confidence),
		Debug:      make([]Point, int(dbg.n)),
	}
	for i := range r.Debug {
		r.Debug[i] = Point{X: float32(dbg.x[i]), Y: float32(dbg.y[i])}
	}
	return r
}

// cstr reads a fixed-size C char array up to its first 0.
func cstr(a []C.char) string {
	b := make([]byte, 0, len(a))
	for _, c := range a {
		if c == 0 {
			break
		}
		b = append(b, byte(c))
	}
	return string(b)
}

// setCstr writes s into a fixed-size C char array, truncated, always 0-terminated.
func setCstr(a []C.char, s string) {
	n := min(len(s), len(a)-1)
	for i := range n {
		a[i] = C.char(s[i])
	}
	a[n] = 0
}

// NaN32 is the float32 NaN, for Result.Heading when there is none.
var NaN32 = float32(math.NaN())
