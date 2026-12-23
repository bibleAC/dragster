package main

import (
	"fmt"
	"os"
	"path/filepath"

	"dragster/gview/source"
)

// saveFrame writes the shown frame as a PGM (S), into images/real/ if it
// exists, so it can go straight into the algorithm bench.
func (v *viewer) saveFrame() {
	if v.px == nil {
		return
	}
	dir := ""
	if st, err := os.Stat("images/real"); err == nil && st.IsDir() {
		dir = "images/real"
	}
	name := filepath.Join(dir, fmt.Sprintf("%s_%05d.pgm", baseName(v.src.Path), v.curSeq))
	w, h := v.src.Size()
	if err := source.WritePGM(name, v.px, w, h); err != nil {
		v.say("%v", err)
		return
	}
	v.say("saved %s", name)
}

// saveWindow writes the records in the plot window as a run log of its own
// in runs/ (W, milestone 9): a live session becomes a log you can play back,
// and a long run can be cut down to the interesting part.
func (v *viewer) saveWindow() {
	n := v.src.Count()
	if n == 0 || v.csvOnly {
		return
	}
	if err := os.MkdirAll("runs", 0o755); err != nil {
		v.say("%v", err)
		return
	}
	a := v.src.IndexAt(v.view0)
	b := max(v.src.IndexAt(v.view1), a)
	name := nextLogName(baseName(v.src.Path))

	opts := source.SaveOpts{Note: "cut from " + baseName(v.src.Path)}
	if v.live {
		algo := ""
		p := defaultParams
		if v.single() {
			algo, p = v.tune.Algos[v.algo].Name, *v.params()
		}
		opts = source.SaveOpts{Algo: &algo, Params: &p, Note: "recorded live by gview"}
	}
	if err := v.src.Save(name, a, b, opts); err != nil {
		v.say("%v", err)
		return
	}
	v.say("saved %s (%d frames)", name, b-a+1)
}

// nextLogName is the first free runs/<prefix>_NNN.log.
func nextLogName(prefix string) string {
	for i := range 1000 {
		name := fmt.Sprintf("runs/%s_%03d.log", prefix, i)
		if _, err := os.Stat(name); os.IsNotExist(err) {
			return name
		}
	}
	return fmt.Sprintf("runs/%s_999.log", prefix)
}

// saveKnobs writes the selected algorithm's knobs to params/<algo>.txt (P)
// and prints the whole parameter set as C for the firmware.
func (v *viewer) saveKnobs() {
	if !v.single() {
		return
	}
	path, c, err := v.tune.Save(v.algo)
	if err != nil {
		v.say("%v", err)
		return
	}
	fmt.Print(c)
	v.say("saved %s", path)
}
