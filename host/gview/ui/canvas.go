package ui

import (
	"image"
	"image/color"
	"math"
)

// Canvas is a small CPU raster for drawing many thin lines, like a plot.
//
// Why not vector paths: Gio draws a path by stencilling it on the GPU every
// frame, and a plot is thousands of tiny segments, which made each frame
// slow (scrubbing lagged behind the mouse). A plot drawn into an image
// once, and only redrawn when what it shows changes, costs the GPU one
// textured rectangle per frame.
type Canvas struct {
	Img *image.RGBA
}

// NewCanvas makes a w x h canvas filled with bg.
func NewCanvas(w, h int, bg color.NRGBA) *Canvas {
	c := &Canvas{Img: image.NewRGBA(image.Rect(0, 0, max(w, 1), max(h, 1)))}
	p := c.Img.Pix
	for i := 0; i < len(p); i += 4 {
		p[i], p[i+1], p[i+2], p[i+3] = bg.R, bg.G, bg.B, 255
	}
	return c
}

// blend mixes colour col into pixel (x, y) with coverage a (0..1).
func (c *Canvas) blend(x, y int, col color.NRGBA, a float32) {
	if x < 0 || y < 0 || x >= c.Img.Rect.Dx() || y >= c.Img.Rect.Dy() || a <= 0 {
		return
	}
	if a > 1 {
		a = 1
	}
	i := y*c.Img.Stride + x*4
	p := c.Img.Pix[i : i+3 : i+3]
	p[0] = uint8(float32(p[0]) + (float32(col.R)-float32(p[0]))*a)
	p[1] = uint8(float32(p[1]) + (float32(col.G)-float32(p[1]))*a)
	p[2] = uint8(float32(p[2]) + (float32(col.B)-float32(p[2]))*a)
}

// HLine draws a one pixel horizontal line at y from x0 to x1.
func (c *Canvas) HLine(x0, x1, y int, col color.NRGBA) {
	for x := x0; x <= x1; x++ {
		c.blend(x, y, col, 1)
	}
}

// VSpan fills column x from y0 to y1 (any order, sub-pixel ends blended).
func (c *Canvas) VSpan(x int, y0, y1 float32, col color.NRGBA) {
	if y0 > y1 {
		y0, y1 = y1, y0
	}
	if y1-y0 < 1 { // at least one pixel tall
		m := (y0 + y1) / 2
		y0, y1 = m-0.5, m+0.5
	}
	for y := int(math.Floor(float64(y0))); float32(y) < y1; y++ {
		top, bot := max(float32(y), y0), min(float32(y+1), y1)
		c.blend(x, y, col, bot-top)
	}
}

// Line draws an antialiased one pixel line (Xiaolin Wu's algorithm).
func (c *Canvas) Line(x0, y0, x1, y1 float32, col color.NRGBA) {
	steep := abs(y1-y0) > abs(x1-x0)
	if steep {
		x0, y0, x1, y1 = y0, x0, y1, x1
	}
	if x0 > x1 {
		x0, x1, y0, y1 = x1, x0, y1, y0
	}
	grad := float32(1)
	if dx := x1 - x0; dx > 0 {
		grad = (y1 - y0) / dx
	}
	plot := func(a, b int, cov float32) {
		if steep {
			c.blend(b, a, col, cov)
		} else {
			c.blend(a, b, col, cov)
		}
	}
	y := y0 + grad*(float32(math.Round(float64(x0)))-x0)
	for x := int(math.Round(float64(x0))); x <= int(math.Round(float64(x1))); x++ {
		fy := float32(math.Floor(float64(y)))
		f := y - fy
		plot(x, int(fy), 1-f)
		plot(x, int(fy)+1, f)
		y += grad
	}
}

func abs(v float32) float32 {
	if v < 0 {
		return -v
	}
	return v
}
