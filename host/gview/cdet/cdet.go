// Package cdet is the viewer's bridge to lib/linedet, the C line detection
// the Teensy runs. The rest of the viewer only sees the Go types here, so it
// never imports "C" itself.
package cdet

/*
#cgo CFLAGS: -I${SRCDIR}/../../../lib/linedet -O2
#cgo LDFLAGS: -lm
#include <stdlib.h>
#include "linedet.h"

// line_algos[] and line_knobs[] have no size in the header, so Go can't index
// them, and Go can't call a C function pointer: these helpers do both in C.
static const char *algo_name(int i) { return line_algos[i].name; }
static bool algo_run(int i, const uint8_t *img, int w, int h, const line_params_t *p,
                     line_result_t *out, line_debug_t *dbg) {
    return line_algos[i].fn(img, w, h, p, out, dbg);
}
static const line_knob_t *knob_at(int i) { return &line_knobs[i]; }
*/
import "C"

import (
	"fmt"
	"unsafe"
)

// Algo is one entry of line_algos[].
type Algo struct {
	Name  string
	index int
}

// Knob is one tunable field of the parameters (line_knobs[]).
type Knob struct {
	Name           string
	Int            bool // whole numbers only
	Min, Max, Step float32
	index          int
}

// Params is a parameter set (line_params_t). Copying it copies the values.
type Params struct{ c C.line_params_t }

// Point is a debug point an algorithm used, in image coordinates.
type Point struct{ X, Y float32 }

// Result is what an algorithm found.
type Result struct {
	Found                       bool
	Offset, Heading, Confidence float32 // Offset: px from centre at the reference row; Heading: deg, NaN if not measured
	Debug                       []Point
}

// Algos lists the detection algorithms, in linedet.c's order.
func Algos() []Algo {
	n := int(C.line_algo_count)
	algos := make([]Algo, n)
	for i := range n {
		algos[i] = Algo{Name: C.GoString(C.algo_name(C.int(i))), index: i}
	}
	return algos
}

// Knobs lists every tunable parameter, for all algorithms.
func Knobs() []Knob {
	n := int(C.line_knob_count)
	knobs := make([]Knob, n)
	for i := range n {
		k := C.knob_at(C.int(i))
		knobs[i] = Knob{
			Name:  C.GoString(k.name),
			Int:   k._type == C.LINE_KNOB_INT,
			Min:   float32(k.min),
			Max:   float32(k.max),
			Step:  float32(k.step),
			index: i,
		}
	}
	return knobs
}

// DefaultParams is the set the bench was tuned with (line_params_default).
func DefaultParams() Params {
	return Params{c: C.line_params_default}
}

// UsedBy reports whether the named algorithm reads this knob.
func (k Knob) UsedBy(algo string) bool {
	cs := C.CString(algo)
	defer C.free(unsafe.Pointer(cs))
	return bool(C.line_knob_used_by(C.knob_at(C.int(k.index)), cs))
}

// Get reads a knob's value (ints come back as whole floats).
func (p *Params) Get(k Knob) float32 {
	return float32(C.line_knob_get(&p.c, C.knob_at(C.int(k.index))))
}

// Set writes a knob's value, clamped to its Min..Max like the C side.
func (p *Params) Set(k Knob, v float32) {
	C.line_knob_set(&p.c, C.knob_at(C.int(k.index)), C.float(v))
}

// RefY is the reference row's centre (where Offset is measured) for an image h rows tall.
func (p *Params) RefY(h int) float32 {
	return float32(C.line_ref_y(&p.c, C.int(h)))
}

// Detect runs one algorithm on a w x h grayscale image (w*h bytes, row by row).
func Detect(img []byte, w, h int, a Algo, p *Params) Result {
	if w <= 0 || h <= 0 || len(img) < w*h {
		panic(fmt.Sprintf("cdet.Detect: image is %d bytes, %dx%d needs %d", len(img), w, h, w*h))
	}
	var res C.line_result_t
	var dbg C.line_debug_t
	C.algo_run(C.int(a.index), (*C.uint8_t)(&img[0]), C.int(w), C.int(h), &p.c, &res, &dbg)
	return goResult(&res, &dbg)
}

// AlgoByName finds an algorithm by name (e.g. the one a log was recorded with).
func AlgoByName(name string) (Algo, bool) {
	for _, a := range Algos() {
		if a.Name == name {
			return a, true
		}
	}
	return Algo{}, false
}
