// Package ui has the drawing helpers the viewer builds on: filled and
// outlined rectangles, lines, and text placed at a point. They work in
// pixels, with the origin at whatever op.Offset is in effect, like the SDL
// helpers in host/common/ui.c.
//
// How drawing works in Gio: nothing is drawn straight away. Every call adds
// operations ("ops") to gtx.Ops, and Gio draws the whole list on the GPU when
// the frame is done. A shape is drawn by pushing a clip (the shape), adding a
// colour, painting, and popping the clip; paint.FillShape does all of that.
package ui

import (
	"image"
	"image/color"
	"math"

	"gioui.org/f32"
	"gioui.org/font"
	"gioui.org/layout"
	"gioui.org/op"
	"gioui.org/op/clip"
	"gioui.org/op/paint"
	"gioui.org/widget/material"
)

// Rect is a rectangle in pixels, like SDL_FRect.
type Rect struct{ X, Y, W, H float32 }

// Contains reports whether the point is inside r.
func (r Rect) Contains(x, y float32) bool {
	return x >= r.X && x < r.X+r.W && y >= r.Y && y < r.Y+r.H
}

// Image is r rounded to whole pixels, the form Gio's clip.Rect takes.
func (r Rect) Image() image.Rectangle {
	return image.Rect(round(r.X), round(r.Y), round(r.X+r.W), round(r.Y+r.H))
}

func round(v float32) int { return int(math.Floor(float64(v) + 0.5)) }

// Fill paints r in c.
func Fill(ops *op.Ops, r Rect, c color.NRGBA) {
	paint.FillShape(ops, c, clip.Rect(r.Image()).Op())
}

// Frame outlines r with a one pixel line, inside r.
func Frame(ops *op.Ops, r Rect, c color.NRGBA) {
	Fill(ops, Rect{r.X, r.Y, r.W, 1}, c)
	Fill(ops, Rect{r.X, r.Y + r.H - 1, r.W, 1}, c)
	Fill(ops, Rect{r.X, r.Y, 1, r.H}, c)
	Fill(ops, Rect{r.X + r.W - 1, r.Y, 1, r.H}, c)
}

// Line draws a straight line width pixels wide.
func Line(ops *op.Ops, x0, y0, x1, y1, width float32, c color.NRGBA) {
	var p Path
	p.Begin(ops)
	p.Seg(x0, y0, x1, y1)
	p.Stroke(c, width)
}

// Path collects many line segments and draws them in one go, which is much
// cheaper than one Line each (a plot has a few thousand).
type Path struct {
	p   clip.Path
	ops *op.Ops
}

// Begin starts recording segments into ops.
func (p *Path) Begin(ops *op.Ops) {
	p.ops = ops
	p.p.Begin(ops)
}

// Seg adds a segment from (x0, y0) to (x1, y1).
func (p *Path) Seg(x0, y0, x1, y1 float32) {
	p.p.MoveTo(f32.Pt(x0, y0))
	p.p.LineTo(f32.Pt(x1, y1))
}

// Stroke draws the segments as lines width pixels wide. clip.Stroke turns a
// path into the outline of a line along it, which is then filled.
func (p *Path) Stroke(c color.NRGBA, width float32) {
	paint.FillShape(p.ops, c, clip.Stroke{Path: p.p.End(), Width: width}.Op())
}

// Text writes s with its top-left corner at (x, y) and returns its width.
// face "" is the theme's default (mono).
func Text(gtx layout.Context, th *material.Theme, face font.Typeface, x, y float32, c color.NRGBA, s string) float32 {
	return text(gtx, th, face, x, y, c, s, false)
}

// TextRight writes s ending at xr and returns its width.
func TextRight(gtx layout.Context, th *material.Theme, face font.Typeface, xr, y float32, c color.NRGBA, s string) float32 {
	return text(gtx, th, face, xr, y, c, s, true)
}

// TextWidth is how wide s would be.
func TextWidth(gtx layout.Context, th *material.Theme, face font.Typeface, s string) float32 {
	m := op.Record(gtx.Ops)
	d := label(gtx, th, face, color.NRGBA{}, s)
	m.Stop() // recorded but never added: measured, not drawn
	return float32(d.Size.X)
}

func text(gtx layout.Context, th *material.Theme, face font.Typeface, x, y float32, c color.NRGBA, s string, right bool) float32 {
	// Lay the label out into a recording first, so its width is known before
	// deciding where it goes (needed to right-align it).
	m := op.Record(gtx.Ops)
	d := label(gtx, th, face, c, s)
	call := m.Stop()
	if right {
		x -= float32(d.Size.X)
	}
	defer op.Offset(image.Pt(round(x), round(y))).Push(gtx.Ops).Pop()
	call.Add(gtx.Ops)
	return float32(d.Size.X)
}

func label(gtx layout.Context, th *material.Theme, face font.Typeface, c color.NRGBA, s string) layout.Dimensions {
	l := material.Body1(th, s)
	l.Color = c
	l.MaxLines = 1
	if face != "" {
		l.Font.Typeface = face
	}
	// No minimum size, and room enough that the text is never wrapped.
	gtx.Constraints = layout.Constraints{Max: image.Pt(1<<20, 1<<20)}
	return l.Layout(gtx)
}

// TriangleDown fills a small downward arrow of width w centred at (cx, cy).
func TriangleDown(ops *op.Ops, cx, cy, w float32, c color.NRGBA) {
	var p clip.Path
	p.Begin(ops)
	p.MoveTo(f32.Pt(cx-w/2, cy-w/4))
	p.LineTo(f32.Pt(cx+w/2, cy-w/4))
	p.LineTo(f32.Pt(cx, cy+w/4))
	p.Close()
	paint.FillShape(ops, c, clip.Outline{Path: p.End()}.Op())
}
