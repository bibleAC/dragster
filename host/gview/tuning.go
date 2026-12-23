package main

import (
	"fmt"
	"image"

	"gioui.org/io/key"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op"

	"dragster/gview/theme"
	"dragster/gview/tune"
	"dragster/gview/ui"
)

// tuneState is the slider panel's memory between frames (milestone 7).
type tuneState struct {
	sel   int     // selected row, index into Visible(algo)
	knob  int     // selected knob, index into tune.Knobs; kept across algorithms
	drag  int     // knob being dragged, -1 none
	rows  int     // rows drawn last frame
	row   [64]int // knob of each row drawn last frame
	track struct{ x, w float32 }
}

// menuState is the algorithm dropdown's.
type menuState struct {
	open         bool
	hover        int
	listY, itemH float32 // where the open list was drawn, for the mouse
}

func (v *viewer) tuningShown() bool { return v.showTuning && v.single() && !v.csvOnly }

// syncKnobs keeps the selection on a knob the current algorithm uses,
// preferring the one selected before (so switching algorithms keeps it).
func (v *viewer) syncKnobs() {
	if !v.single() {
		v.knobs.drag = -1
		return
	}
	vis := v.tune.Visible(v.algo)
	ks := &v.knobs
	ks.sel = 0
	for i, k := range vis {
		if k == ks.knob {
			ks.sel = i
		}
	}
	if len(vis) > 0 {
		ks.knob = vis[ks.sel]
	}
}

// tuningPanel lists the knobs the selected algorithm uses, each with a
// slider: drag it, turn the wheel over it, right click to reset. Changed
// knobs are amber; the tick on the track is the default.
func (v *viewer) tuningPanel(gtx layout.Context) layout.Dimensions {
	size := gtx.Constraints.Max
	v.knobs.rows = 0
	if !v.tuningShown() {
		return layout.Dimensions{Size: size}
	}
	lh := lineH(gtx)
	xr := float32(size.X)
	ui.Text(gtx, v.th, theme.Display, 0, 0, theme.Amber, "TUNING")
	tw := ui.TextWidth(gtx, v.th, theme.Display, "TUNING")
	ui.Fill(gtx.Ops, ui.Rect{X: tw + dp(gtx, 10), Y: lh / 2, W: xr - tw - dp(gtx, 10), H: 1}, theme.Line)
	y0 := lh + dp(gtx, 4)

	vis := v.tune.Visible(v.algo)
	maxRows := int((float32(size.Y) - y0 - dp(gtx, 14)) / lh)
	if maxRows < 1 || len(vis) == 0 {
		return layout.Dimensions{Size: size}
	}
	ks := &v.knobs
	more := len(vis) > maxRows
	rows := len(vis)
	if more {
		rows = maxRows - 1 // the last line says "a-b of n"
	}
	first := 0
	if ks.sel >= rows {
		first = ks.sel - rows + 1 // scroll to keep the selected knob in view
	}

	// Columns: name | slider | value, sized in mono characters.
	charW := ui.TextWidth(gtx, v.th, "", "M")
	trackX := charW*19 + dp(gtx, 10) // longest knob name: edge_max_width_frac
	trackR := xr - charW*6 - dp(gtx, 12)
	ks.track.x, ks.track.w = trackX, trackR-trackX
	p := v.params()

	for i := range min(rows, len(ks.row)) {
		vi := first + i
		k := v.tune.Knobs[vis[vi]]
		val := p.Get(k)
		changed := tune.Changed(p, k)
		ry := y0 + lh*float32(i)
		row := ui.Rect{X: -dp(gtx, 6), Y: ry - dp(gtx, 3), W: xr + dp(gtx, 12), H: lh}
		if vi == ks.sel {
			ui.Fill(gtx.Ops, row, theme.Hover)
			ui.Fill(gtx.Ops, ui.Rect{X: row.X, Y: row.Y, W: 3, H: row.H}, theme.Amber)
		}
		c := theme.Text
		if changed {
			c = theme.Amber
		}
		ui.Text(gtx, v.th, "", 0, ry, c, k.Name)
		ui.TextRight(gtx, v.th, "", xr, ry, c, tune.Format(k, val))
		v.drawSlider(gtx, ui.Rect{X: trackX, Y: row.Y, W: trackR - trackX, H: row.H}, k, val, changed, vis[vi] == ks.drag)

		ks.row[i] = vis[vi]
		ks.rows = i + 1
		area(gtx, row.Image(), &v.tags.knobRow[i])
	}
	if more {
		ui.Text(gtx, v.th, "", 0, y0+lh*float32(rows), theme.Faint,
			fmt.Sprintf("%d-%d of %d", first+1, first+rows, len(vis)))
	}
	return layout.Dimensions{Size: size}
}

func (v *viewer) drawSlider(gtx layout.Context, t ui.Rect, k knobT, val float32, changed, active bool) {
	cy := t.Y + t.H/2
	hx := t.X + t.W*tune.Frac(k, val)
	dx := t.X + t.W*tune.Frac(k, defaultParams.Get(k))
	fill := theme.Teal
	if changed {
		fill = theme.Amber
	}
	handle := theme.Text
	if active {
		handle = theme.AmberLight
	}
	ui.Fill(gtx.Ops, ui.Rect{X: t.X, Y: cy - 2, W: t.W, H: 4}, theme.Line)    // track
	ui.Fill(gtx.Ops, ui.Rect{X: t.X, Y: cy - 2, W: hx - t.X, H: 4}, fill)     // filled part
	ui.Fill(gtx.Ops, ui.Rect{X: dx - 1, Y: cy - 6, W: 2, H: 12}, theme.Muted) // default tick
	ui.Fill(gtx.Ops, ui.Rect{X: hx - 3, Y: cy - 7, W: 6, H: 14}, handle)      // handle
}

// knobsInput handles the mouse on the slider rows drawn last frame.
func (v *viewer) knobsInput(gtx layout.Context) {
	ks := &v.knobs
	p := v.params()
	for i := range ks.rows {
		for {
			ev, ok := gtx.Event(pointerFilter(&v.tags.knobRow[i]))
			if !ok {
				break
			}
			e, ok := ev.(pointer.Event)
			if !ok || p == nil {
				continue
			}
			kn := ks.row[i]
			k := v.tune.Knobs[kn]
			atX := func() float32 { return tune.AtFrac(k, (e.Position.X-ks.track.x)/ks.track.w) }
			switch e.Kind {
			case pointer.Press:
				ks.knob = kn
				v.syncKnobs()
				if e.Buttons.Contain(pointer.ButtonSecondary) {
					tune.Reset(p, k)
				} else if e.Position.X >= ks.track.x-8 && e.Position.X <= ks.track.x+ks.track.w+8 {
					ks.drag = kn
					p.Set(k, atX())
				}
			case pointer.Drag:
				if ks.drag == kn {
					p.Set(k, atX())
				}
			case pointer.Release, pointer.Cancel:
				ks.drag = -1
			case pointer.Scroll:
				ks.knob = kn
				v.syncKnobs()
				steps := float32(1)
				if e.Modifiers.Contain(key.ModShift) {
					steps = 10
				}
				if e.Scroll.Y > 0 { // wheel down: smaller
					steps = -steps
				}
				tune.Step(p, k, steps)
			}
			v.detDirty = true
		}
	}
}

// ---------- algorithm dropdown ----------

// menuEntries: the algorithms, then "all (compare)".
func (v *viewer) menuEntries() int { return len(v.tune.Algos) + 1 }

func (v *viewer) entryName(i int) string {
	if i < len(v.tune.Algos) {
		return v.tune.Algos[i].Name
	}
	return "all (compare)"
}

// menuBox draws the closed dropdown, and the open list on top of everything.
func (v *viewer) menuBox(gtx layout.Context, nameColor colorT) layout.Dimensions {
	lh := lineH(gtx)
	w := float32(gtx.Constraints.Max.X)
	box := ui.Rect{X: -dp(gtx, 6), Y: 0, W: w + dp(gtx, 12), H: lh + dp(gtx, 6)}
	bg, border := theme.Raised, theme.Line
	if v.menu.open {
		bg, border = theme.Hover, theme.Amber
	}
	ui.Fill(gtx.Ops, box, bg)
	ui.Frame(gtx.Ops, box, border)
	ty := dp(gtx, 3)
	if v.single() {
		ui.Text(gtx, v.th, "", 0, ty, nameColor, v.entryName(v.algo))
		ui.TextRight(gtx, v.th, "", w-dp(gtx, 22), ty, theme.Muted, fmt.Sprintf("%d / %d", v.algo+1, len(v.tune.Algos)))
	} else {
		ui.Text(gtx, v.th, "", 0, ty, theme.Text, v.entryName(v.algo))
	}
	ui.TriangleDown(gtx.Ops, w-dp(gtx, 6), box.Y+box.H/2, dp(gtx, 10), theme.Text)
	area(gtx, box.Image(), &v.tags.menuBox)

	if v.menu.open {
		// op.Defer draws a recording after everything else in the frame, at
		// this same position: that puts the list on top of the panels below.
		m := op.Record(gtx.Ops)
		v.menuList(gtx, box)
		op.Defer(gtx.Ops, m.Stop())
	}
	return layout.Dimensions{Size: image.Pt(int(w), int(box.H+dp(gtx, 8)))}
}

func (v *viewer) menuList(gtx layout.Context, box ui.Rect) {
	n := v.menuEntries()
	ih := lineH(gtx) + dp(gtx, 4)
	list := ui.Rect{X: box.X, Y: box.Y + box.H, W: box.W, H: ih*float32(n) + dp(gtx, 4)}
	v.menu.listY, v.menu.itemH = list.Y+dp(gtx, 2), ih

	// Under the list, a target covering the whole window: a click anywhere
	// else closes the menu (and doesn't reach what is underneath).
	area(gtx, image.Rect(-1<<15, -1<<15, 1<<15, 1<<15), &v.tags.menuOutside)

	ui.Fill(gtx.Ops, list, theme.SurfaceLow)
	ui.Frame(gtx.Ops, list, theme.Line)
	xr := box.X + box.W - dp(gtx, 6)
	for i := range n {
		item := ui.Rect{X: list.X + 1, Y: v.menu.listY + ih*float32(i), W: list.W - 2, H: ih}
		if i == v.menu.hover {
			ui.Fill(gtx.Ops, item, theme.Hover)
		}
		ty := item.Y + dp(gtx, 3)
		if i < len(v.tune.Algos) {
			ui.Text(gtx, v.th, "", 0, ty, theme.AlgoColor(i), v.entryName(i))
			ui.TextRight(gtx, v.th, "", xr-dp(gtx, 22), ty, theme.Faint, fmt.Sprint(i+1))
		} else {
			ui.Text(gtx, v.th, "", 0, ty, theme.Text, v.entryName(i))
		}
		if i == v.algo {
			ui.TextRight(gtx, v.th, "", xr, ty, theme.Amber, "*")
		}
	}
	area(gtx, list.Image(), &v.tags.menuList)
}

// menuInput: click the box to open it, wheel over it to change algorithm;
// in the open list, hover and click.
func (v *viewer) menuInput(gtx layout.Context) {
	n := v.menuEntries()
	for {
		ev, ok := gtx.Event(pointerFilter(&v.tags.menuBox))
		if !ok {
			break
		}
		e, ok := ev.(pointer.Event)
		if !ok {
			continue
		}
		switch {
		case e.Kind == pointer.Press && !v.menu.open:
			v.menu.open, v.menu.hover = true, v.algo
		case e.Kind == pointer.Press:
			v.menu.open = false
		case e.Kind == pointer.Scroll && e.Scroll.Y != 0 && !v.menu.open:
			if e.Scroll.Y > 0 {
				v.algo = (v.algo + 1) % n
			} else {
				v.algo = (v.algo + n - 1) % n
			}
			v.detDirty = true
		}
	}
	for {
		ev, ok := gtx.Event(pointer.Filter{Target: &v.tags.menuList,
			Kinds:   pointer.Press | pointer.Move | pointer.Enter | pointer.Scroll,
			ScrollY: pointer.ScrollRange{Min: -1 << 20, Max: 1 << 20}})
		if !ok {
			break
		}
		e, ok := ev.(pointer.Event)
		if !ok || !v.menu.open || v.menu.itemH <= 0 {
			continue
		}
		item := int((e.Position.Y - v.menu.listY) / v.menu.itemH)
		if item < 0 || item >= n {
			continue
		}
		switch e.Kind {
		case pointer.Move, pointer.Enter:
			v.menu.hover = item
		case pointer.Press:
			v.algo, v.menu.open, v.detDirty = item, false, true
		}
	}
	for {
		ev, ok := gtx.Event(pointerFilter(&v.tags.menuOutside))
		if !ok {
			break
		}
		if e, ok := ev.(pointer.Event); ok && e.Kind == pointer.Press {
			v.menu.open = false
		}
	}
}

// menuKey: Up/Down move in the open list, Enter picks, Esc closes.
func (v *viewer) menuKey(name key.Name) bool {
	n := v.menuEntries()
	switch name {
	case key.NameUpArrow:
		v.menu.hover = (v.menu.hover + n - 1) % n
	case key.NameDownArrow:
		v.menu.hover = (v.menu.hover + 1) % n
	case key.NameReturn, key.NameEnter:
		v.algo, v.menu.open, v.detDirty = v.menu.hover, false, true
	case key.NameEscape:
		v.menu.open = false
	default:
		return false
	}
	return true
}
