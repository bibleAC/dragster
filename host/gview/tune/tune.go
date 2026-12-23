// Package tune keeps one parameter set per detection algorithm, loaded from
// and saved to params/<algo>.txt (one "name value" per line, only the knobs
// that algorithm uses), like host/common/tune.c. It has no UI: the viewer's
// slider panel reads and changes the sets through it.
package tune

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"dragster/gview/cdet"
)

const (
	Dir    = "params"
	legacy = "params.txt" // old shared file, read first if it exists
)

type Tune struct {
	Algos  []cdet.Algo
	Knobs  []cdet.Knob
	params []cdet.Params
}

// Load starts every algorithm from the defaults, then params.txt, then
// params/<algo>.txt. msgs says which files were loaded, for the viewer to print.
func Load() (t *Tune, msgs []string) {
	t = &Tune{Algos: cdet.Algos(), Knobs: cdet.Knobs()}
	t.params = make([]cdet.Params, len(t.Algos))
	for a, algo := range t.Algos {
		t.params[a] = cdet.DefaultParams()
		t.loadFile(legacy, &t.params[a])
		path := filepath.Join(Dir, algo.Name+".txt")
		if n := t.loadFile(path, &t.params[a]); n > 0 {
			msgs = append(msgs, fmt.Sprintf("loaded %d knobs from %s", n, path))
		}
	}
	return t, msgs
}

// Params is algorithm a's parameter set; changes to it are kept.
func (t *Tune) Params(a int) *cdet.Params { return &t.params[a] }

// Visible lists the knobs (indices into Knobs) algorithm a uses.
func (t *Tune) Visible(a int) []int {
	var vis []int
	for i, k := range t.Knobs {
		if k.UsedBy(t.Algos[a].Name) {
			vis = append(vis, i)
		}
	}
	return vis
}

// loadFile reads "name value" pairs into p; it returns how many knobs it set.
func (t *Tune) loadFile(path string, p *cdet.Params) int {
	b, err := os.ReadFile(path)
	if err != nil {
		return 0
	}
	f := strings.Fields(string(b))
	n := 0
	for i := 0; i+1 < len(f); i += 2 {
		v, err := strconv.ParseFloat(f[i+1], 32)
		if err != nil {
			break // like fscanf: stop at the first line that doesn't parse
		}
		for _, k := range t.Knobs {
			if k.Name == f[i] {
				p.Set(k, float32(v))
				n++
			}
		}
	}
	return n
}

// Save writes algorithm a's knobs to params/<algo>.txt and returns the path,
// plus the whole parameter set as C, to paste into the firmware.
func (t *Tune) Save(a int) (path, cCode string, err error) {
	name := t.Algos[a].Name
	if err := os.Mkdir(Dir, 0o755); err != nil && !errors.Is(err, fs.ErrExist) {
		return "", "", err
	}
	p := &t.params[a]
	var b strings.Builder
	for _, k := range t.Knobs {
		if k.UsedBy(name) {
			fmt.Fprintf(&b, "%s %s\n", k.Name, strconv.FormatFloat(float64(p.Get(k)), 'g', 6, 32))
		}
	}
	path = filepath.Join(Dir, name+".txt")
	if err := os.WriteFile(path, []byte(b.String()), 0o644); err != nil {
		return "", "", err
	}
	return path, t.CCode(a), nil
}

// CCode prints algorithm a's whole parameter set as a C initialiser.
func (t *Tune) CCode(a int) string {
	p := &t.params[a]
	var b strings.Builder
	fmt.Fprintf(&b, "const line_params_t line_params_%s = {\n", t.Algos[a].Name)
	for _, k := range t.Knobs {
		if k.Int {
			fmt.Fprintf(&b, "    .%-20s = %d,\n", k.Name, int(p.Get(k)))
		} else {
			fmt.Fprintf(&b, "    .%-20s = %.4ff,\n", k.Name, p.Get(k))
		}
	}
	b.WriteString("};\n")
	return b.String()
}

// Step changes a knob by steps of its Step (clamped).
func Step(p *cdet.Params, k cdet.Knob, steps float32) { p.Set(k, p.Get(k)+steps*k.Step) }

// Reset puts a knob back to its default.
func Reset(p *cdet.Params, k cdet.Knob) {
	d := cdet.DefaultParams()
	p.Set(k, d.Get(k))
}

// Changed reports whether a knob differs from its default by more than half a step.
func Changed(p *cdet.Params, k cdet.Knob) bool {
	d := cdet.DefaultParams()
	diff := p.Get(k) - d.Get(k)
	return diff > k.Step/2 || diff < -k.Step/2
}

// Frac is where v sits between the knob's Min and Max, 0..1 (for a slider).
func Frac(k cdet.Knob, v float32) float32 {
	if k.Max <= k.Min {
		return 0
	}
	return min(max((v-k.Min)/(k.Max-k.Min), 0), 1)
}

// AtFrac is the knob value at f (0..1) along a slider, snapped to the knob's step.
func AtFrac(k cdet.Knob, f float32) float32 {
	f = min(max(f, 0), 1)
	v := k.Min + f*(k.Max-k.Min)
	steps := float32(int((v-k.Min)/k.Step + 0.5))
	return k.Min + steps*k.Step
}

// Format shows a knob value: polarity by name, ints whole, floats with as
// many decimals as the step needs.
func Format(k cdet.Knob, v float32) string {
	switch {
	case k.Name == "polarity":
		switch int(v) {
		case 1:
			return "dark"
		case 2:
			return "light"
		}
		return "auto"
	case k.Int:
		return strconv.Itoa(int(v))
	}
	dec := 3
	switch {
	case k.Step >= 1:
		dec = 0
	case k.Step >= 0.1:
		dec = 1
	case k.Step >= 0.01:
		dec = 2
	}
	return strconv.FormatFloat(float64(v), 'f', dec, 32)
}
