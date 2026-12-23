package main

import (
	"fmt"
	"image"
	"math"
	"path/filepath"
	"strings"

	"gioui.org/layout"
	"gioui.org/op/clip"
	"gioui.org/op/paint"
	"gioui.org/unit"
	"gioui.org/widget/material"

	"dragster/gview/cdet"
	"dragster/gview/theme"
	"dragster/gview/ui"
)

const sidebarW = 480 // dp

// sidebar is the panel on the right: a status bar, then the run or camera,
// the frame, the robot's and the PC's detection, the focus meter, the
// tuning sliders, and the key help at the bottom.
//
// It is built from small widgets stacked by a vertical layout.Flex: each
// row is a layout.Rigid (as tall as it needs); the tuning panel is Flexed,
// so it gets whatever height is left between the panels and the help.
func (v *viewer) sidebar(gtx layout.Context) layout.Dimensions {
	size := image.Pt(int(dp(gtx, sidebarW)), gtx.Constraints.Max.Y)
	gtx.Constraints = layout.Exact(size) // this widget is exactly this big
	paint.FillShape(gtx.Ops, theme.Surface, clip.Rect{Max: size}.Op())
	ui.Fill(gtx.Ops, ui.Rect{W: 1, H: float32(size.Y)}, theme.Line)

	in := layout.Inset{Left: unit.Dp(pad), Right: unit.Dp(pad)}
	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(v.bar),
		layout.Rigid(layout.Spacer{Height: unit.Dp(10)}.Layout),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return in.Layout(gtx, v.panels)
		}),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return in.Layout(gtx, v.tuningPanel) // tuning.go
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return in.Layout(gtx, v.help)
		}),
	)
}

// bar is the beige bar at the top, as on the desktop.
func (v *viewer) bar(gtx layout.Context) layout.Dimensions {
	size := image.Pt(gtx.Constraints.Max.X, int(lineH(gtx)+dp(gtx, 10)))
	paint.FillShape(gtx.Ops, theme.Bar, clip.Rect{Max: size}.Op())
	x, y := dp(gtx, pad), dp(gtx, 5)
	w := ui.Text(gtx, v.th, theme.Display, x, y, theme.BarText, "DRAGSTER")
	mode := "LOG"
	if v.live {
		mode = "LIVE"
	}
	ui.Text(gtx, v.th, theme.Display, x+w+dp(gtx, 10), y, theme.BarMuted, mode)

	right := "PLAYING"
	switch {
	case v.flash != "":
		right = v.flash
	case v.live && v.paused:
		right = fmt.Sprintf("PAUSED  %.0f fps", v.fps)
	case v.live:
		right = fmt.Sprintf("REC  %.0f fps", v.fps)
	case v.paused:
		right = "PAUSED"
	}
	ui.TextRight(gtx, v.th, "", float32(size.X)-dp(gtx, pad), y, theme.BarText, right)
	return layout.Dimensions{Size: size}
}

// ---------- row widgets ----------

// label is one line of text; too long, it ends in "…".
func (v *viewer) label(c colorT, s string) layout.Widget {
	return func(gtx layout.Context) layout.Dimensions {
		l := material.Body1(v.th, s)
		l.Color = c
		l.MaxLines = 1
		d := l.Layout(gtx)
		d.Size.Y = max(d.Size.Y, int(lineH(gtx))) // every row one line tall, like the C viewer
		return d
	}
}

// text is a row with one line of text.
func (v *viewer) text(c colorT, s string) layout.FlexChild {
	return layout.Rigid(v.label(c, s))
}

// textLR is a row with text on the left and on the right.
func (v *viewer) textLR(lc colorT, l string, rc colorT, r string) layout.FlexChild {
	return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{}.Layout(gtx,
			layout.Flexed(1, v.label(lc, l)), // takes the width the right part leaves
			layout.Rigid(v.label(rc, r)),
		)
	})
}

// kv is a "name ........ value" row.
func (v *viewer) kv(name string, c colorT, value string) layout.FlexChild {
	return v.textLR(theme.Muted, name, c, value)
}

func gap(dpH float32) layout.FlexChild {
	return layout.Rigid(layout.Spacer{Height: unit.Dp(dpH)}.Layout)
}

// heading is a section title in the display font with a rule after it.
func (v *viewer) heading(title string) layout.FlexChild {
	return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		w := ui.Text(gtx, v.th, theme.Display, 0, 0, theme.Amber, title)
		lh := lineH(gtx)
		if lx := w + dp(gtx, 10); lx < float32(gtx.Constraints.Max.X) {
			ui.Fill(gtx.Ops, ui.Rect{X: lx, Y: lh / 2, W: float32(gtx.Constraints.Max.X) - lx, H: 1}, theme.Line)
		}
		return layout.Dimensions{Size: image.Pt(gtx.Constraints.Max.X, int(lh+dp(gtx, 4)))}
	})
}

// ---------- panels ----------

func (v *viewer) panels(gtx layout.Context) layout.Dimensions {
	var rows []layout.FlexChild
	add := func(c ...layout.FlexChild) { rows = append(rows, c...) }
	n := v.src.Count()
	w, h := v.src.Size()

	if v.live {
		add(v.heading("CAMERA"))
		c := theme.Red
		if strings.HasPrefix(v.status, "streaming") {
			c = theme.Text
		}
		add(v.text(c, v.status))
		frame := "-"
		if n > 0 {
			frame = fmt.Sprintf("%d x %d   %.1f fps", w, h, v.fps)
		}
		add(v.kv("frame", theme.Text, frame))
		add(v.kv("buffer", theme.Text, fmt.Sprintf("%d frames  %.1f s", n, v.src.Duration()/1000)))
	} else {
		add(v.heading("RUN"))
		add(v.text(theme.Text, baseName(v.src.Path)))
		if v.src.Hdr.Note != "" {
			add(v.text(theme.Muted, v.src.Hdr.Note))
		}
		dur := v.src.Duration()
		frames := fmt.Sprintf("%d", n)
		if !v.src.TimeIsRows {
			rate := 0.0
			if dur > 0 {
				rate = float64(n-1) * 1000 / float64(dur)
			}
			frames = fmt.Sprintf("%d in %.2f s (%.0f/s)", n, dur/1000, rate)
		}
		if v.csvOnly {
			add(v.kv("rows", theme.Text, frames))
		} else {
			add(v.kv("frames", theme.Text, frames))
			c := theme.Text
			if v.src.Dropped() > 0 {
				c = theme.Red
			}
			add(v.kv("dropped", c, fmt.Sprint(v.src.Dropped())))
		}
		if v.src.CSV != nil {
			nCSV := 0
			for _, s := range v.series {
				if s.kind == seriesCSV {
					nCSV++
				}
			}
			add(v.kv("metrics", theme.Text, fmt.Sprintf("%d from %s.csv", nCSV, baseName(v.src.CSVPath))))
		} else {
			add(v.kv("metrics", theme.Faint, "no CSV"))
		}
	}
	add(gap(6))

	if n > 0 {
		r := v.src.Rec(v.idx)
		add(v.heading("FRAME"))
		pos := fmt.Sprintf("%d / %d   %.1f ms", v.idx+1, n, v.src.TMs(v.idx))
		if v.src.TimeIsRows {
			pos = fmt.Sprintf("%d / %d", v.idx+1, n)
		}
		if v.csvOnly {
			add(v.kv("row", theme.Text, pos))
		} else {
			add(v.kv("record", theme.Text, pos))
		}
		if !v.live && !v.csvOnly {
			var d uint32
			if v.idx > 0 {
				d = r.FrameNo - v.src.Rec(v.idx-1).FrameNo
			}
			add(v.kv("camera frame", theme.Text, fmt.Sprintf("%d  (+%d)", r.FrameNo, d)))
		}
		if !v.csvOnly {
			add(v.kv("loop", theme.Text, fmt.Sprintf("%.2f ms  detect %d us", float32(r.LoopUs)/1000, r.DetectUs)))
		}
		add(gap(6))
	}

	var robot *cdet.Result
	if !v.live && !v.csvOnly && n > 0 {
		robot = &v.src.Rec(v.idx).Det
		add(v.heading("ROBOT"))
		name := v.src.Hdr.Algo
		if name == "" {
			name = "?"
		}
		if v.robotAlgo < 0 {
			add(v.textLR(theme.Orange, name, theme.Red, "not in this build"))
		} else {
			add(v.text(theme.Orange, name))
		}
		if robot.Found {
			add(v.text(theme.Text, formatResult(robot)))
		} else {
			add(v.text(theme.Red, "no line found"))
		}
		add(gap(6))
	}

	if !v.csvOnly {
		title, c := "PC DETECTION", theme.Teal
		if v.live {
			title, c = "DETECTION", theme.Orange
		}
		add(v.heading(title))
		add(layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return v.menuBox(gtx, c) // tuning.go
		}))
		switch {
		case !v.detectOn:
			add(v.text(theme.Faint, "off  (D to switch on)"))
		case !v.single():
			add(v.text(theme.Faint, "              offset    head"))
			for a, al := range v.tune.Algos {
				res := &v.det[a].res
				off, hd := "-", "-"
				if res.Found {
					off = fmt.Sprintf("%+.1f", res.Offset)
					if !isNaN(res.Heading) {
						hd = fmt.Sprintf("%+.1f", res.Heading)
					}
				}
				c := theme.Faint
				if res.Found {
					c = theme.AlgoColor(a)
				}
				add(v.text(c, fmt.Sprintf("%-11s %8s %7s", al.Name, off, hd)))
			}
		case v.px != nil:
			d := &v.det[v.algo]
			us := fmt.Sprintf("%.0f us", d.us)
			if d.res.Found {
				add(v.textLR(theme.Text, formatResult(&d.res), theme.Faint, us))
			} else {
				add(v.textLR(theme.Red, "no line found", theme.Faint, us))
			}
			if robot != nil && d.res.Found && robot.Found {
				dOff := d.res.Offset - robot.Offset
				dHd := d.res.Heading - robot.Heading
				same := math.Abs(float64(dOff)) < 0.05 && (isNaN(dHd) || math.Abs(float64(dHd)) < 0.05)
				switch {
				case same:
					add(v.kv("vs robot", theme.Green, "same"))
				case isNaN(dHd):
					add(v.kv("vs robot", theme.Amber, fmt.Sprintf("%+.2f px", dOff)))
				default:
					add(v.kv("vs robot", theme.Amber, fmt.Sprintf("%+.2f px  %+.2f deg", dOff, dHd)))
				}
			}
		}
		add(gap(6))
	}

	if v.showFocus && v.px != nil {
		add(v.heading("FOCUS"))
		add(v.kv("sharpness  (R reset best)", theme.Text, formatValue(v.sharp)))
		add(layout.Rigid(v.focusBar))
	}
	return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
}

// focusBar shows the sharpness against the best seen: green when within 3%.
func (v *viewer) focusBar(gtx layout.Context) layout.Dimensions {
	w := float32(gtx.Constraints.Max.X)
	bar := ui.Rect{Y: dp(gtx, 2), W: w, H: dp(gtx, 8)}
	ui.Fill(gtx.Ops, bar, theme.Raised)
	if v.best > 0 {
		ratio := v.sharp / v.best
		c := theme.Amber
		if ratio > 0.97 {
			c = theme.Green
		}
		ui.Fill(gtx.Ops, ui.Rect{Y: bar.Y, W: w * ratio, H: bar.H}, c)
	}
	return layout.Dimensions{Size: image.Pt(int(w), int(dp(gtx, 18)))}
}

var helpMain = []string{
	"Space play  [ ] or , . speed  Q quit",
	"Left/Right frame  Z zoom out",
	"A algo  D detect  T tune  F focus",
	"S save frame  W save log  P knobs",
}

// help is the key list at the bottom of the sidebar.
func (v *viewer) help(gtx layout.Context) layout.Dimensions {
	rows := []layout.FlexChild{
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			ui.Fill(gtx.Ops, ui.Rect{W: float32(gtx.Constraints.Max.X), H: 1}, theme.LineSoft)
			return layout.Dimensions{Size: image.Pt(gtx.Constraints.Max.X, int(dp(gtx, 8)))}
		}),
	}
	for _, s := range helpMain {
		rows = append(rows, v.text(theme.Faint, s))
	}
	if v.tuningShown() {
		rows = append(rows, v.text(theme.Faint, "Up/Down knob  - + change  X reset"))
	}
	rows = append(rows, gap(pad))
	return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
}

// "+12.3 px  -4.5 deg  0.98" (heading "-" if the algorithm gives none)
func formatResult(r *cdet.Result) string {
	hd := "-"
	if !isNaN(r.Heading) {
		hd = fmt.Sprintf("%+.1f", r.Heading)
	}
	return fmt.Sprintf("%+.1f px  %s deg  %.2f", r.Offset, hd, r.Confidence)
}

// baseName: "runs/run_7.log" -> "run_7"
func baseName(path string) string {
	b := filepath.Base(path)
	if i := strings.IndexByte(b, '.'); i >= 0 {
		b = b[:i]
	}
	return b
}
