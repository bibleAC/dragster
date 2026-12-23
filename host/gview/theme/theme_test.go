package theme

import "testing"

func TestLoadFaces(t *testing.T) {
	for _, f := range []string{"Oxanium", "MartianMono Nerd Font"} {
		p, err := findFont(f)
		if err != nil {
			t.Fatal(err)
		}
		faces, err := loadFaces(p)
		if err != nil {
			t.Fatal(err)
		}
		for _, fc := range faces {
			t.Logf("%s: typeface %q weight %v", f, fc.Font.Typeface, fc.Font.Weight)
		}
	}
}

func TestFindFont(t *testing.T) {
	for _, f := range []string{"Oxanium", "MartianMono Nerd Font", "NoSuchFont"} {
		p, err := findFont(f)
		t.Log(f, "->", p, err)
	}
}

func TestLoad(t *testing.T) {
	if _, err := Load(); err != nil {
		t.Fatal(err)
	}
}
