package theme

import "image/color"

func rgb(c uint32) color.NRGBA {
	return color.NRGBA{
		R: uint8(c >> 16),
		G: uint8(c >> 8),
		B: uint8(c),
		A: 0xff,
	}
}

var (
	Desk       = rgb(0x171613) // window background
	Surface    = rgb(0x211f1b) // panels
	SurfaceLow = rgb(0x1b1a16)
	Raised     = rgb(0x2a2722) // buttons, slider tracks
	Hover      = rgb(0x34302a)
	Line       = rgb(0x3a362f) // borders, grid
	LineSoft   = rgb(0x2f2c26)
	Text       = rgb(0xe8e0cc)
	Muted      = rgb(0x9a917e)
	Faint      = rgb(0x6b6455)
	Amber      = rgb(0xf2a93b) // accent
	AmberLight = rgb(0xffc56b)
	Orange     = rgb(0xe8612c)
	Teal       = rgb(0x5fa39c)
	Green      = rgb(0x8fd69b)
	Red        = rgb(0xd0533a)
	Blue       = rgb(0x6f9fc0)
	Cyan       = rgb(0x8ccbe0)
	Bar        = rgb(0xe6dfcd) // light status bar
	BarText    = rgb(0x2a2620)
	BarMuted   = rgb(0x6b6352)
)
