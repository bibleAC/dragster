package main

import (
	"fmt"
	"image"

	"gioui.org/io/pointer"
	"gioui.org/layout"

	"dragster/gview/theme"
	"dragster/gview/ui"
)

// Layout of the timeline row and the plots under it, in dp.
const (
	pad       = 12  // window margin
	labelW    = 200 // plot names + values column, left of the plots
	timelineH = 14
)

// timelineRect is where the timeline goes inside its row, in pixels.
func timelineRect(gtx layout.Context, rowW int) ui.Rect {
	x := dp(gtx, pad+labelW)
	return ui.Rect{X: x, Y: dp(gtx, 10), W: float32(rowW) - x - dp(gtx, pad), H: dp(gtx, timelineH)}
}

// timelineRow draws the whole buffer or run as a bar (milestone 5): red
// where the line was lost, amber where camera frames were dropped, the plot
// window outlined and the current record as a bright mark. Left of it, the
// playback state.
func (v *viewer) timelineRow(gtx layout.Context) layout.Dimensions {
	size := image.Pt(gtx.Constraints.Max.X, int(dp(gtx, 10+timelineH+10)))
	tl := timelineRect(gtx, size.X)
	ui.Fill(gtx.Ops, tl, theme.Raised)

	n := v.src.Count()
	if n > 0 {
		t0, t1 := v.src.TMs(0), v.src.TMs(n-1)
		span := max(t1-t0, 1)
		xAt := func(t float32) float32 { return tl.X + tl.W*(t-t0)/span }
		for i := range n {
			r := v.src.Rec(i)
			x := xAt(v.src.TMs(i))
			if !v.csvOnly && v.detectOn && (!v.live || v.single()) && !r.Det.Found {
				ui.Fill(gtx.Ops, ui.Rect{X: x, Y: tl.Y, W: 2, H: tl.H}, theme.Red)
			}
			if i > 0 && r.Dropped != v.src.Rec(i-1).Dropped {
				ui.Fill(gtx.Ops, ui.Rect{X: x - 1, Y: tl.Y, W: 3, H: tl.H / 2}, theme.Amber)
			}
		}
		a, b := max(xAt(v.view0), tl.X), min(xAt(v.view1), tl.X+tl.W)
		ui.Frame(gtx.Ops, ui.Rect{X: a, Y: tl.Y - 2, W: max(2, b-a), H: tl.H + 4}, theme.Muted)
		cx := xAt(v.src.TMs(v.idx))
		ui.Fill(gtx.Ops, ui.Rect{X: cx - 1, Y: tl.Y - 3, W: 3, H: tl.H + 6}, theme.Text)
	}

	state, c := "paused", theme.Muted
	switch {
	case v.live && !v.paused:
		state, c = "live", theme.Green
	case !v.live && !v.paused:
		state, c = fmt.Sprintf("playing %.2fx", speeds[v.speed]), theme.Green
	case !v.live:
		state = fmt.Sprintf("paused %.2fx", speeds[v.speed])
	}
	ui.Text(gtx, v.th, "", dp(gtx, pad), tl.Y+tl.H/2-lineH(gtx)/2, c, state)

	// The mouse target: the timeline and a little above and below, so it's
	// easy to grab. Events come back in this row's coordinates.
	r := tl.Image()
	r.Min.Y -= int(dp(gtx, 6))
	r.Max.Y += int(dp(gtx, 6))
	area(gtx, r, &v.tags.timeline)
	v.timelineX, v.timelineW = tl.X, tl.W
	return layout.Dimensions{Size: size}
}

// timelineInput: press or drag on the timeline jumps there.
func (v *viewer) timelineInput(gtx layout.Context) {
	for {
		ev, ok := gtx.Event(pointerFilter(&v.tags.timeline))
		if !ok {
			break
		}
		e, ok := ev.(pointer.Event)
		if !ok || v.src.Count() == 0 || v.timelineW <= 0 {
			continue
		}
		if e.Kind == pointer.Press || e.Kind == pointer.Drag {
			n := v.src.Count()
			t0, t1 := v.src.TMs(0), v.src.TMs(n-1)
			t := t0 + (t1-t0)*(e.Position.X-v.timelineX)/v.timelineW
			v.newIdx, v.jumped = v.src.IndexAt(t), true
		}
	}
}

// position moves to where input and playback want this frame, and keeps
// the plot window on it.
func (v *viewer) position() {
	n := v.src.Count()
	if v.jumped {
		v.paused = true // live: looking back freezes the buffer; log: stops playback
	}
	if !v.live && !v.paused && n > 0 {
		v.playT += float32(v.now.Sub(v.lastTick).Seconds()*1000) * speeds[v.speed]
		v.newIdx = v.src.IndexAt(v.playT)
		if v.playT >= v.src.Duration() {
			v.paused, v.newIdx = true, n-1
		}
	}
	v.lastTick = v.now
	if n == 0 {
		return
	}
	v.idx = min(max(v.newIdx, 0), n-1)
	v.curSeq = v.src.Seq(v.idx)

	// Plot window: follow "now" live, keep the cursor in view otherwise.
	lo, hi := v.src.TMs(0), v.src.TMs(n-1)
	if !v.viewSet {
		v.view0, v.view1, v.viewSet = lo, max(hi, lo+1), true
	}
	span := v.view1 - v.view0
	tc := v.src.TMs(v.idx)
	switch {
	case v.live && !v.paused:
		v.view1, v.view0 = hi, hi-span
	case tc < v.view0 || tc > v.view1:
		if tc > v.view1 {
			v.view0 = tc - 0.9*span
		} else {
			v.view0 = tc - 0.1*span
		}
		v.view0 = max(min(v.view0, hi-span), lo)
		v.view1 = v.view0 + span
	}
}

// zoomAll puts the plot window back on the whole buffer or run (Z).
func (v *viewer) zoomAll() {
	n := v.src.Count()
	if n < 2 {
		return
	}
	v.view0, v.view1 = v.src.TMs(0), v.src.TMs(n-1)
	if v.live && !v.paused {
		v.view0 = v.view1 - max(v.view1-v.view0, liveSpanMs)
	}
}
