package main

import (
	"fmt"
	"image"
	"math"

	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op"
	"gioui.org/op/clip"
	"gioui.org/op/paint"

	"dragster/gview/source"
	"dragster/gview/theme"
	"dragster/gview/ui"
)

// Plot sizes, in dp.
const (
	plotH    = 46 // smallest plot; taller when there is room
	plotHMax = 150
	plotGap  = 4
)

// series is what one plot shows: a value from the frame record, one of the
// log's own channels, or a column of the metrics CSV.
type series struct {
	name  string
	color colorT
	kind  seriesKind
	index int // fixed*, channel or CSV column
}

type seriesKind int

const (
	seriesFixed seriesKind = iota
	seriesChannel
	seriesCSV
)

const (
	fixedOffset = iota
	fixedHeading
	fixedConfidence
	fixedLoop
	fixedDetect
	nFixed
)

// makeSeries lists every plot: the detection and timing, then the log's
// channels, then every numeric CSV column (its key column is the time axis).
func makeSeries(src *source.Source) []series {
	fixedName := [nFixed]string{"offset px", "heading deg", "confidence", "loop ms", "detect us"}
	fixedCol := [nFixed]colorT{theme.Orange, theme.Amber, theme.Muted, theme.Red, theme.Muted}
	cols := []colorT{theme.Teal, theme.Green, theme.Blue, theme.AmberLight, theme.Cyan,
		theme.AlgoColors[3], theme.AlgoColors[4], theme.AlgoColors[5]}
	next := 0
	nextCol := func() colorT { next++; return cols[(next-1)%len(cols)] }

	var s []series
	if !src.CSVOnly {
		for k := range nFixed {
			s = append(s, series{name: fixedName[k], color: fixedCol[k], kind: seriesFixed, index: k})
		}
		for c, name := range src.Hdr.Channels {
			s = append(s, series{name: name, color: nextCol(), kind: seriesChannel, index: c})
		}
	}
	if src.CSV != nil {
		for c, name := range src.CSV.Names {
			if c == src.CSV.KeyCol || !src.CSV.Numeric(c) {
				continue
			}
			s = append(s, series{name: name, color: nextCol(), kind: seriesCSV, index: c})
		}
	}
	return s
}

var nan32 = float32(math.NaN())

// value is series se for record i.
func (v *viewer) value(i int, se *series) float32 {
	if se.kind == seriesCSV {
		return v.src.CSVValue(i, se.index)
	}
	r := v.src.Rec(i)
	if se.kind == seriesChannel {
		if se.index < len(r.Channels) {
			return r.Channels[se.index]
		}
		return nan32
	}
	switch se.index {
	case fixedOffset:
		if r.Det.Found {
			return r.Det.Offset
		}
	case fixedHeading:
		if r.Det.Found {
			return r.Det.Heading
		}
	case fixedConfidence:
		if r.Det.Found {
			return r.Det.Confidence
		}
		return 0
	case fixedLoop:
		if r.LoopUs != 0 {
			return float32(r.LoopUs) / 1000
		}
	case fixedDetect:
		if r.DetectUs != 0 {
			return float32(r.DetectUs)
		}
	}
	return nan32
}

// samples are the points of one plot: one per record, or, for a CSV with
// its own times next to a log, one per CSV row (metrics at full rate even
// when frames were logged less often).
type samples struct {
	v    *viewer
	se   *series
	rows bool
}

func (v *viewer) samplesOf(se *series) samples {
	return samples{v: v, se: se, rows: se.kind == seriesCSV && v.src.CSVTimed()}
}

func (s samples) count() int {
	if s.rows {
		return s.v.src.CSV.Rows
	}
	return s.v.src.Count()
}

func (s samples) t(i int) float32 {
	if s.rows {
		return s.v.src.CSVRowTMs(i)
	}
	return s.v.src.TMs(i)
}

func (s samples) val(i int) float32 {
	if s.rows {
		return s.v.src.CSV.Get(i, s.se.index)
	}
	return s.v.value(i, s.se)
}

func (s samples) first(t float32) int {
	if s.rows {
		return max(s.v.src.CSVRowAt(t), 0)
	}
	return s.v.src.IndexAt(t)
}

// valueAt is the value shown next to the plot: at the record, or the last
// CSV row before it.
func (v *viewer) valueAt(se *series, idx int) float32 {
	s := v.samplesOf(se)
	if !s.rows {
		return v.value(idx, se)
	}
	row := v.src.CSVRowAt(v.src.TMs(idx))
	if row < 0 {
		return nan32
	}
	return v.src.CSV.Get(row, se.index)
}

func formatValue(f float32) string {
	a := math.Abs(float64(f))
	switch {
	case isNaN(f):
		return "-"
	case a >= 1e5:
		return fmt.Sprintf("%.3g", f)
	case a >= 100:
		return fmt.Sprintf("%.0f", f)
	case a >= 10:
		return fmt.Sprintf("%.1f", f)
	}
	return fmt.Sprintf("%.2f", f)
}

// plotsView draws one plot per series, as many as fit, with their names and
// current values in a column on the left (milestone 6).
func (v *viewer) plotsView(gtx layout.Context) layout.Dimensions {
	size := gtx.Constraints.Max
	lh := lineH(gtx)
	x := dp(gtx, pad+labelW)
	plotsW := float32(size.X) - x - dp(gtx, pad)
	avail := float32(size.Y) - lh - dp(gtx, 8) // time labels under the plots
	ph, gap := dp(gtx, plotH), dp(gtx, plotGap)
	nS := len(v.series)

	rows := max(1, int((avail+gap)/(ph+gap)))
	h := ph
	if nS > 0 && nS <= rows { // few plots: make them taller
		h = min(dp(gtx, plotHMax), (avail+gap)/float32(nS)-gap)
	}
	v.plotFirst = max(min(v.plotFirst, nS-rows), 0)
	shown := min(rows, nS-v.plotFirst)
	plotsH := float32(shown) * (h + gap)
	v.plotsX, v.plotsW, v.plotsH = x, plotsW, plotsH

	n := v.src.Count()
	if n > 0 {
		for s := range shown {
			se := &v.series[v.plotFirst+s]
			y := float32(s) * (h + gap)
			r := ui.Rect{X: x, Y: y, W: plotsW, H: h}
			lo, hi := v.drawPlot(gtx, v.plotFirst+s, r)
			ui.Text(gtx, v.th, "", dp(gtx, pad), y+2, se.color, se.name)
			ui.TextRight(gtx, v.th, "", dp(gtx, pad+labelW-12), y+h-lh, theme.Text, formatValue(v.valueAt(se, v.idx)))
			ui.Text(gtx, v.th, "", x+4, y+1, theme.Faint, formatValue(hi))
			ui.Text(gtx, v.th, "", x+4, y+h-lh, theme.Faint, formatValue(lo))
		}
		if shown > 0 {
			// The current record, across all plots.
			if tc := v.src.TMs(v.idx); tc >= v.view0 && tc <= v.view1 {
				cx := x + plotsW*(tc-v.view0)/(v.view1-v.view0)
				ui.Fill(gtx.Ops, ui.Rect{X: cx, Y: 0, W: 1, H: plotsH - gap}, theme.Text)
			}
			left, right := v.windowLabels()
			ui.Text(gtx, v.th, "", x, plotsH, theme.Faint, left)
			ui.TextRight(gtx, v.th, "", x+plotsW, plotsH, theme.Faint, right)
			if nS > shown {
				ui.Text(gtx, v.th, "", dp(gtx, pad), plotsH, theme.Faint,
					fmt.Sprintf("%d-%d of %d", v.plotFirst+1, v.plotFirst+shown, nS))
			}
		}
	}

	// Mouse targets: the plots (click/drag jumps, wheel zooms) and the names
	// column (wheel scrolls through the plots).
	area(gtx, image.Rect(int(x), 0, int(x+plotsW), int(plotsH)), &v.tags.plots)
	area(gtx, image.Rect(int(dp(gtx, pad)), 0, int(dp(gtx, pad+labelW)), int(plotsH)), &v.tags.labels)
	return layout.Dimensions{Size: size}
}

// windowLabels are the times at the plot window's edges. Live: seconds back
// from the newest frame; log: ms from the start; CSV without times: rows.
func (v *viewer) windowLabels() (string, string) {
	tNew := v.src.Duration()
	switch {
	case v.live:
		right := "now"
		if v.view1 < tNew {
			right = fmt.Sprintf("%.1f s", (v.view1-tNew)/1000)
		}
		return fmt.Sprintf("%.1f s", (v.view0-tNew)/1000), right
	case v.src.TimeIsRows:
		return fmt.Sprintf("row %.0f", v.view0), fmt.Sprintf("row %.0f", v.view1)
	}
	return fmt.Sprintf("%.0f ms", v.view0), fmt.Sprintf("%.0f ms", v.view1)
}

// plotImage is a plot drawn into an image, kept while what it shows stays
// the same: the series, the window, the size and the data. Scrubbing only
// moves the cursor line, so the plots are drawn once, not every frame.
type plotImage struct {
	key    plotKey
	img    paint.ImageOp
	lo, hi float32
}

type plotKey struct {
	view0, view1 float32
	w, h         int
	n            int    // records
	next         uint32 // live: changes with every pushed frame
}

// drawPlot draws series k into r, from its cached image when it is still
// right, and returns the vertical range it used.
func (v *viewer) drawPlot(gtx layout.Context, k int, r ui.Rect) (lo, hi float32) {
	if len(v.plotCache) != len(v.series) {
		v.plotCache = make([]plotImage, len(v.series))
	}
	key := plotKey{view0: v.view0, view1: v.view1, w: int(r.W), h: int(r.H),
		n: v.src.Count(), next: v.src.NextSeq()}
	pc := &v.plotCache[k]
	if pc.key != key || pc.img == (paint.ImageOp{}) {
		var img *image.RGBA
		img, pc.lo, pc.hi = v.rasterPlot(&v.series[k], key.w, key.h)
		pc.img, pc.key = paint.NewImageOp(img), key
	}
	defer op.Offset(image.Pt(int(r.X), int(r.Y))).Push(gtx.Ops).Pop()
	defer clip.Rect{Max: image.Pt(key.w, key.h)}.Push(gtx.Ops).Pop()
	pc.img.Add(gtx.Ops)
	paint.PaintOp{}.Add(gtx.Ops)
	return pc.lo, pc.hi
}

// rasterPlot draws one series over the plot window [view0, view1] into a
// w x h image. Each pixel column gets the min/max of the samples under it,
// so long runs stay fast and spikes stay visible; the columns are joined so
// the line has no gaps.
func (v *viewer) rasterPlot(se *series, w, h int) (img *image.RGBA, lo, hi float32) {
	c := ui.NewCanvas(w, h, theme.SurfaceLow)
	sm := v.samplesOf(se)
	first, n := sm.first(v.view0), sm.count()

	// Vertical range: the samples in the window, plus a margin.
	lo, hi = float32(math.Inf(1)), float32(math.Inf(-1))
	for i := first; i < n; i++ {
		t := sm.t(i)
		if isNaN(t) {
			continue
		}
		if t > v.view1 {
			break
		}
		if val := sm.val(i); !isNaN(val) {
			lo, hi = min(lo, val), max(hi, val)
		}
	}
	if lo > hi {
		lo, hi = 0, 1
	}
	if hi-lo < 1e-6 {
		lo, hi = lo-0.5, hi+0.5
	}
	m := 0.08 * (hi - lo)
	lo, hi = lo-m, hi+m
	span := hi - lo
	yOf := func(val float32) float32 { return float32(h) * (hi - val) / span }

	if lo < 0 && hi > 0 {
		c.HLine(0, w-1, int(yOf(0)), theme.LineSoft)
	}

	havePrev := false
	var prevX, prevY float32
	i := first
	for col := range w {
		ta := v.view0 + (v.view1-v.view0)*float32(col)/float32(w)
		tb := v.view0 + (v.view1-v.view0)*float32(col+1)/float32(w)
		clo, chi, cfirst, clast := float32(math.Inf(1)), float32(math.Inf(-1)), nan32, nan32
		for i < n && (isNaN(sm.t(i)) || sm.t(i) < tb) {
			t, val := sm.t(i), sm.val(i)
			if !isNaN(t) && t >= ta && !isNaN(val) {
				if isNaN(cfirst) {
					cfirst = val
				}
				clast = val
				clo, chi = min(clo, val), max(chi, val)
			}
			i++
		}
		if isNaN(cfirst) {
			continue
		}
		x := float32(col) + 0.5
		if havePrev && x-prevX > 1.5 { // across empty columns
			c.Line(prevX, prevY, x, yOf(cfirst), se.color)
		} else if havePrev {
			c.VSpan(col, prevY, yOf(cfirst), se.color)
		}
		c.VSpan(col, yOf(chi), yOf(clo), se.color)
		prevX, prevY, havePrev = x, yOf(clast), true
	}
	return c.Img, lo, hi
}

// plotsInput: on the plots, press or drag jumps to that time and the wheel
// zooms around the mouse; on the names column the wheel scrolls the plots.
func (v *viewer) plotsInput(gtx layout.Context) {
	n := v.src.Count()
	for {
		ev, ok := gtx.Event(pointerFilter(&v.tags.plots))
		if !ok {
			break
		}
		e, ok := ev.(pointer.Event)
		if !ok || n == 0 || v.plotsW <= 0 {
			continue
		}
		fx := (e.Position.X - v.plotsX) / v.plotsW // 0..1 across the plots
		switch e.Kind {
		case pointer.Press, pointer.Drag:
			v.newIdx, v.jumped = v.src.IndexAt(v.view0+(v.view1-v.view0)*fx), true
		case pointer.Scroll:
			if e.Scroll.Y != 0 && n > 1 {
				v.zoom(e.Scroll.Y < 0, fx) // Gio: negative Y = wheel up
			}
		}
	}
	for {
		ev, ok := gtx.Event(pointerFilter(&v.tags.labels))
		if !ok {
			break
		}
		if e, ok := ev.(pointer.Event); ok && e.Kind == pointer.Scroll {
			if e.Scroll.Y > 0 {
				v.plotFirst++
			} else if e.Scroll.Y < 0 {
				v.plotFirst--
			}
		}
	}
}

// zoom narrows (in) or widens the plot window around fraction fx of it.
func (v *viewer) zoom(in bool, fx float32) {
	n := v.src.Count()
	lo, hi := v.src.TMs(0), v.src.TMs(n-1)
	f := float32(1.25)
	if in {
		f = 0.8
	}
	following := v.live && !v.paused
	var a, b float32
	if following { // keep the right edge on "now"
		b = v.view1
		a = b - (v.view1-v.view0)*f
	} else {
		tm := v.view0 + (v.view1-v.view0)*fx
		a = tm - (tm-v.view0)*f
		b = tm + (v.view1-tm)*f
	}
	if b-a < 20 {
		c := (a + b) / 2
		a, b = c-10, c+10
	}
	if b-a > hi-lo && !v.live {
		a, b = lo, hi
	}
	if a < lo && !following {
		b += lo - a
		a = lo
	}
	if b > hi && !following {
		a -= b - hi
		b = hi
	}
	v.view0, v.view1 = a, b
}
