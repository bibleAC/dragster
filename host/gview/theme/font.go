package theme

import (
	"fmt"
	"os"
	"os/exec"
	"strings"

	"gioui.org/font"
	"gioui.org/font/opentype"
	"gioui.org/text"
	"gioui.org/unit"
	"gioui.org/widget/material"
)

func findFont(family string) (string, error) {
	out, err := exec.Command("fc-match", "-f", "%{file}", family).Output()
	if err != nil {
		return "", fmt.Errorf("fc-match %s: %w", family, err)
	}
	path := strings.TrimSpace(string(out))

	out, err = exec.Command("fc-match", "-f", "%{family}", family).Output()
	if err != nil {
		return "", fmt.Errorf("fc-match %s: %w", family, err)
	}
	got := strings.TrimSpace(string(out))

	if !strings.Contains(strings.ToLower(got), strings.ToLower(family)) {
		return "", fmt.Errorf("font %q not installed (fc-match offers %q)", family, got)
	}
	return path, nil
}

// loadFaces reads a font file and parses every face in it (a .ttc can hold several).
func loadFaces(path string) ([]font.FontFace, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	faces, err := opentype.ParseCollection(data)
	if err != nil {
		return nil, fmt.Errorf("parse %s: %w", path, err)
	}
	return faces, nil
}

// The families as Gio names them (see go test -v ./theme).
const (
	Mono    font.Typeface = "MartianMono NF" // body text, numbers
	Display font.Typeface = "Oxanium"        // headings
)

// fontconfig family to search for -> typeface Gio sees in the file
var families = []struct {
	search string
	face   font.Typeface
}{
	{"MartianMono Nerd Font", Mono},
	{"Oxanium", Display},
}

// Load finds the MERIDIAN fonts and returns a theme that uses them, with the
// mono font as default. Call it once: it reads the font files.
func Load() (*material.Theme, error) {
	var faces []font.FontFace
	for _, f := range families {
		path, err := findFont(f.search)
		if err != nil {
			return nil, err
		}
		ff, err := loadFaces(path)
		if err != nil {
			return nil, err
		}
		faces = append(faces, ff...)
	}

	th := material.NewTheme()
	th.Shaper = text.NewShaper(text.NoSystemFonts(), text.WithCollection(faces))
	th.Face = Mono
	th.TextSize = unit.Sp(15)
	th.Palette.Fg = Text
	th.Palette.Bg = Desk
	th.Palette.ContrastBg = Amber // used by buttons, sliders, focus
	th.Palette.ContrastFg = Desk
	return th, nil
}
