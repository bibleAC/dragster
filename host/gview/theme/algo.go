package theme

import "image/color"

// AlgoColors tell the detection algorithms apart in the overlay and the
// "all (compare)" table, in line_algos[] order (UI_ALGO_COLORS in ui.c).
var AlgoColors = []color.NRGBA{
	rgb(0xf2a93b), rgb(0x8fd69b), rgb(0x6f9fc0), rgb(0xd2a8d6),
	rgb(0x7cc2ba), rgb(0xd0533a), rgb(0xffc56b), rgb(0x8ccbe0),
}

// AlgoColor is algorithm a's colour.
func AlgoColor(a int) color.NRGBA { return AlgoColors[max(a, 0)%len(AlgoColors)] }
