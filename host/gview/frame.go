package main

import (
	"image"
	"math"

	"gioui.org/f32"
	"gioui.org/layout"
	"gioui.org/op"
	"gioui.org/op/clip"
	"gioui.org/op/paint"

	"dragster/gview/cdet"
	"dragster/gview/theme"
	"dragster/gview/ui"
)

// frameImage turns w*h grey pixels into an image op. Gio caches image ops by
// the image they were made from, so a changed frame must be a new image,
// never the old one rewritten. FilterNearest scales up without blurring, so
// you see exactly the pixels the robot saw.
func frameImage(px []byte, w, h int) paint.ImageOp {
	img := &image.Gray{Pix: px, Stride: w, Rect: image.Rect(0, 0, w, h)}
	op := paint.NewImageOp(img)
	op.Filter = paint.FilterNearest
	return op
}

// frameView draws the camera frame as large as fits, with the reference row
// and the detections on top (milestone 4).
func (v *viewer) frameView(gtx layout.Context) layout.Dimensions {
	size := gtx.Constraints.Max
	m := dp(gtx, 8)
	areaR := ui.Rect{X: m, Y: m, W: float32(size.X) - 2*m, H: float32(size.Y) - m}
	if v.px == nil {
		msg := "no pixels logged for this frame"
		if v.src.Count() == 0 {
			msg = "no image yet"
		}
		ui.Text(gtx, v.th, "", dp(gtx, 20), dp(gtx, 20), theme.Faint, msg)
		return layout.Dimensions{Size: size}
	}

	w, h := v.src.Size()
	dst := fit(w, h, areaR)
	v.drawImage(gtx, dst, w, h)
	ui.Frame(gtx.Ops, ui.Rect{X: dst.X - 1, Y: dst.Y - 1, W: dst.W + 2, H: dst.H + 2}, theme.Line)

	// Reference row: where the offset is measured.
	refParams := v.params()
	if refParams == nil {
		refParams = &v.robotParams
	}
	v.drawRefRow(gtx, dst, w, h, refParams)

	if v.detectOn {
		if !v.single() { // every algorithm, each in its colour
			for a := range v.tune.Algos {
				v.drawDetection(gtx, dst, w, h, v.tune.Params(a), &v.det[a].res, theme.AlgoColor(a), false)
			}
		} else {
			c := theme.Teal
			if v.live {
				c = theme.Orange
			}
			v.drawDetection(gtx, dst, w, h, v.params(), &v.det[v.algo].res, c, v.live)
		}
	}
	if !v.live && v.src.Count() > 0 { // what the robot saw, on top
		v.drawDetection(gtx, dst, w, h, &v.robotParams, &v.src.Rec(v.idx).Det, theme.Orange, true)
	}
	return layout.Dimensions{Size: size}
}

// fit is the largest rectangle with the image's aspect ratio that fits in
// r, centred in it.
func fit(w, h int, r ui.Rect) ui.Rect {
	s := min(r.W/float32(w), r.H/float32(h))
	dw, dh := float32(w)*s, float32(h)*s
	return ui.Rect{X: r.X + (r.W-dw)/2, Y: r.Y + (r.H-dh)/2, W: dw, H: dh}
}

// drawImage paints the frame into dst. An image op paints in its own pixel
// coordinates, so scale and move the coordinate system first (op.Affine),
// clip to the image, then paint.
func (v *viewer) drawImage(gtx layout.Context, dst ui.Rect, w, h int) {
	tr := f32.Affine2D{}.
		Scale(f32.Point{}, f32.Pt(dst.W/float32(w), dst.H/float32(h))).
		Offset(f32.Pt(dst.X, dst.Y))
	defer op.Affine(tr).Push(gtx.Ops).Pop()
	defer clip.Rect{Max: image.Pt(w, h)}.Push(gtx.Ops).Pop()
	v.img.Add(gtx.Ops)
	paint.PaintOp{}.Add(gtx.Ops)
}

// toScreen maps image coordinates (pixel centres at +0.5) into dst.
func toScreen(dst ui.Rect, w, h int, x, y float32) (float32, float32) {
	return dst.X + x*dst.W/float32(w), dst.Y + y*dst.H/float32(h)
}

// drawRefRow marks the reference row with a short cyan tick on each side.
func (v *viewer) drawRefRow(gtx layout.Context, dst ui.Rect, w, h int, p *cdet.Params) {
	_, y := toScreen(dst, w, h, 0, p.RefY(h))
	l := dp(gtx, 24)
	ui.Fill(gtx.Ops, ui.Rect{X: dst.X, Y: y - 1, W: l, H: 3}, theme.Cyan)
	ui.Fill(gtx.Ops, ui.Rect{X: dst.X + dst.W - l, Y: y - 1, W: l, H: 3}, theme.Cyan)
}

// drawDetection draws a detected line: across the whole frame when the
// algorithm measured a heading, else a short mark on the reference row.
// withPoints adds the debug points (the pixels the algorithm used).
func (v *viewer) drawDetection(gtx layout.Context, dst ui.Rect, w, h int, p *cdet.Params,
	res *cdet.Result, c colorT, withPoints bool) {
	if !res.Found {
		return
	}
	yref := p.RefY(h)
	xref := float32(w)/2 + res.Offset
	width := dp(gtx, 3)
	if isNaN(res.Heading) {
		x0, y0 := toScreen(dst, w, h, xref, yref-10)
		_, y1 := toScreen(dst, w, h, xref, yref+10)
		ui.Fill(gtx.Ops, ui.Rect{X: x0 - width/2, Y: y0, W: width, H: y1 - y0}, c) // a rectangle is cheaper than a path
	} else {
		// x(y) = xref + (yref - y) * tan(heading), over the full height.
		k := float32(math.Tan(float64(res.Heading) * math.Pi / 180))
		x0, y0 := toScreen(dst, w, h, xref+yref*k, 0)
		x1, y1 := toScreen(dst, w, h, xref+(yref-float32(h))*k, float32(h))
		// Keep the line inside the frame when it leans far out of it.
		defer clip.Rect(dst.Image()).Push(gtx.Ops).Pop()
		ui.Line(gtx.Ops, x0, y0, x1, y1, width, c)
	}
	if withPoints {
		sz := max(dp(gtx, 4), 1.5*dst.W/float32(w))
		for _, pt := range res.Debug {
			x, y := toScreen(dst, w, h, pt.X, pt.Y)
			ui.Fill(gtx.Ops, ui.Rect{X: x - sz/2, Y: y - sz/2, W: sz, H: sz}, theme.AmberLight)
		}
	}
}

func isNaN(f float32) bool { return f != f }
