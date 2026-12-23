package main

import (
	"image"

	"gioui.org/io/event"
	"gioui.org/io/key"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op/clip"

	"dragster/gview/cdet"
	"dragster/gview/tune"
)

// input handles this frame's keyboard and mouse events. Gio queues events
// for the targets (tags) the last frame registered, and gtx.Event hands them
// out one at a time, filtered: so all input can be read here, at the top of
// the frame, before anything is drawn.
func (v *viewer) input(gtx layout.Context) {
	v.keys(gtx)
	v.timelineInput(gtx) // timeline.go
	v.plotsInput(gtx)    // plots.go
	v.menuInput(gtx)     // tuning.go
	v.knobsInput(gtx)    // tuning.go
}

// keyFilters lists the keys the viewer wants. A key.Filter without Focus
// matches wherever the keyboard focus is, which is right for shortcuts.
// Optional: ModShift lets Shift+key through too (Shift+Left steps 10).
var keyFilters = func() []event.Filter {
	var f []event.Filter
	for _, n := range []key.Name{
		key.NameSpace, key.NameLeftArrow, key.NameRightArrow, key.NameHome, key.NameEnd,
		key.NameUpArrow, key.NameDownArrow, key.NameEscape, key.NameReturn, key.NameEnter,
		key.NameDeleteBackward, ",", ".", "-", "=", "+",
		"A", "D", "T", "F", "R", "Z", "S", "W", "P", "Q", "X",
	} {
		f = append(f, key.Filter{Name: n, Optional: key.ModShift})
	}
	return f
}()

// textInputArea registers the whole window as a target for typed text.
// Keys behind AltGr, like [ and ] on a Portuguese keyboard, are best read as
// the text they type (key.EditEvent) rather than as keys; text only goes to
// the target that has the keyboard focus, so the viewer keeps it.
func (v *viewer) textInputArea(gtx layout.Context) {
	defer clip.Rect{Max: gtx.Constraints.Max}.Push(gtx.Ops).Pop()
	event.Op(gtx.Ops, &v.tags.text)
}

func (v *viewer) keys(gtx layout.Context) {
	filters := append(keyFilters, key.FocusFilter{Target: &v.tags.text})
	for {
		ev, ok := gtx.Event(filters...)
		if !ok {
			break
		}
		switch e := ev.(type) {
		case key.FocusEvent:
			if !e.Focus { // something took the focus: take it back next frame
				gtx.Execute(key.FocusCmd{Tag: &v.tags.text})
			}
		case key.EditEvent:
			switch e.Text {
			case "[":
				v.speed = max(v.speed-1, 0)
			case "]":
				v.speed = min(v.speed+1, len(speeds)-1)
			}
		case key.Event:
			if e.State == key.Press {
				v.key(e)
			}
		}
	}
	// Ask for the focus until we have it (the first frame, mostly).
	if !gtx.Focused(&v.tags.text) {
		gtx.Execute(key.FocusCmd{Tag: &v.tags.text})
	}
}

// key acts on one key press.
func (v *viewer) key(e key.Event) {
	shift := e.Modifiers.Contain(key.ModShift)
	n := v.src.Count()

	if v.menu.open && v.menuKey(e.Name) { // tuning.go: the open dropdown gets Up/Down/Enter/Esc
		return
	}
	if v.showTuning && v.single() && !v.csvOnly && v.tuneKey(e.Name, shift) {
		v.detDirty = true
		return
	}

	step := 1
	if shift {
		step = 10
	}
	switch e.Name {
	case key.NameEscape, "Q":
		v.quit = true
	case key.NameSpace:
		if v.live {
			v.paused = !v.paused
		} else {
			if v.paused && v.idx == n-1 {
				v.newIdx = 0 // replay from the start
			}
			v.paused = !v.paused
			if n > 0 {
				v.playT = v.src.TMs(v.newIdx)
			}
			v.lastTick = v.now
		}
	case key.NameRightArrow:
		v.newIdx, v.jumped = v.idx+step, true
	case key.NameLeftArrow:
		v.newIdx, v.jumped = v.idx-step, true
	case key.NameHome:
		v.newIdx, v.jumped = 0, true
	case key.NameEnd:
		v.newIdx, v.jumped = n-1, true
	case ",":
		v.speed = max(v.speed-1, 0)
	case ".":
		v.speed = min(v.speed+1, len(speeds)-1)
	case "A":
		steps := len(v.tune.Algos) + 1 // the algorithms, then "all"
		if shift {
			v.algo = (v.algo + steps - 1) % steps
		} else {
			v.algo = (v.algo + 1) % steps
		}
		v.detDirty = true
	case "D":
		v.detectOn = !v.detectOn
		v.detDirty = true
	case "T":
		v.showTuning = !v.showTuning
	case "F":
		v.showFocus = !v.showFocus
	case "R":
		v.best = v.sharp
	case "Z":
		v.zoomAll()
	case "S":
		v.saveFrame() // save.go
	case "W":
		v.saveWindow()
	case "P":
		v.saveKnobs()
	}
}

// tuneKey handles the tuning keys; true if a parameter changed.
func (v *viewer) tuneKey(name key.Name, shift bool) bool {
	vis := v.tune.Visible(v.algo)
	if len(vis) == 0 {
		return false
	}
	ks := &v.knobs
	k := v.tune.Knobs[ks.knob]
	p := v.params()
	mult := float32(1)
	if shift {
		mult = 10
	}
	switch name {
	case key.NameUpArrow: // selection only: nothing changed
		ks.sel = (ks.sel + len(vis) - 1) % len(vis)
		ks.knob = vis[ks.sel]
		return false
	case key.NameDownArrow:
		ks.sel = (ks.sel + 1) % len(vis)
		ks.knob = vis[ks.sel]
		return false
	case "=", "+":
		tune.Step(p, k, mult)
	case "-":
		tune.Step(p, k, -mult)
	case key.NameDeleteBackward:
		tune.Reset(p, k)
	case "X":
		*p = cdet.DefaultParams()
	default:
		return false
	}
	return true
}

// area registers rect r (pixels, in the current coordinates) as the target
// tag for pointer events. Events then arrive with positions relative to the
// current offset, i.e. in the same coordinates the widget drew in.
func area(gtx layout.Context, r image.Rectangle, tag event.Tag) {
	defer clip.Rect(r).Push(gtx.Ops).Pop()
	event.Op(gtx.Ops, tag)
}

// pointerFilter wants presses, drags, releases and the wheel on tag.
func pointerFilter(tag event.Tag) pointer.Filter {
	return pointer.Filter{
		Target:  tag,
		Kinds:   pointer.Press | pointer.Drag | pointer.Release | pointer.Cancel | pointer.Scroll,
		ScrollY: pointer.ScrollRange{Min: -1 << 20, Max: 1 << 20},
	}
}
