package cdet

import (
	"math"
	"testing"
)

// stripe is a 320x240 floor (180) with a dark vertical line (40) on columns
// 190..209: its centre is x = 200, so every algorithm should report +40.
func stripe() (img []byte, w, h int) {
	w, h = 320, 240
	img = make([]byte, w*h)
	for y := range h {
		for x := range w {
			v := byte(180)
			if x >= 190 && x < 210 {
				v = 40
			}
			img[y*w+x] = v
		}
	}
	return img, w, h
}

func TestDetect(t *testing.T) {
	img, w, h := stripe()
	p := DefaultParams()
	for _, a := range Algos() {
		r := Detect(img, w, h, a, &p)
		t.Logf("%-10s found=%v offset=%6.2f heading=%6.2f conf=%.2f debug=%d",
			a.Name, r.Found, r.Offset, r.Heading, r.Confidence, len(r.Debug))
		if !r.Found {
			t.Errorf("%s: no line found", a.Name)
			continue
		}
		if math.Abs(float64(r.Offset-40)) > 2 {
			t.Errorf("%s: offset %.2f, want 40 +- 2", a.Name, r.Offset)
		}
	}
}

func TestKnobs(t *testing.T) {
	knobs := Knobs()
	if len(knobs) == 0 {
		t.Fatal("no knobs")
	}
	p := DefaultParams()
	for _, k := range knobs {
		mid := (k.Min + k.Max) / 2
		if k.Int {
			mid = float32(math.Round(float64(mid)))
		}
		p.Set(k, mid)
		if got := p.Get(k); got != mid {
			t.Errorf("%s: set %v, got %v", k.Name, mid, got)
		}
		p.Set(k, k.Max+1000) // out of range: clamped
		if got := p.Get(k); got != k.Max {
			t.Errorf("%s: set above max, got %v, want %v", k.Name, got, k.Max)
		}
	}
	t.Logf("%d knobs; edges uses: %v", len(knobs), func() (names []string) {
		for _, k := range knobs {
			if k.UsedBy("edges") {
				names = append(names, k.Name)
			}
		}
		return
	}())
}
