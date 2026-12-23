package tune

import (
	"os"
	"strings"
	"testing"
)

func TestSaveLoad(t *testing.T) {
	t.Chdir(t.TempDir())
	tn, msgs := Load()
	if len(tn.Algos) == 0 || len(msgs) != 0 {
		t.Fatalf("algos %d msgs %v", len(tn.Algos), msgs)
	}
	a := 0
	vis := tn.Visible(a)
	if len(vis) == 0 {
		t.Fatal("algorithm 0 uses no knobs")
	}
	k := tn.Knobs[vis[0]]
	p := tn.Params(a)
	Step(p, k, 3)
	want := p.Get(k)
	if !Changed(p, k) {
		t.Fatal("not changed after 3 steps")
	}
	path, c, err := tn.Save(a)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(c, "line_params_"+tn.Algos[a].Name) {
		t.Fatalf("C code:\n%s", c)
	}
	b, _ := os.ReadFile(path)
	t.Logf("%s:\n%s", path, b)

	tn2, msgs := Load()
	if got := tn2.Params(a).Get(k); got-want > 1e-5 || want-got > 1e-5 || len(msgs) != 1 {
		t.Fatalf("reloaded %s = %v, want %v (msgs %v)", k.Name, got, want, msgs)
	}
	Reset(tn2.Params(a), k)
	if Changed(tn2.Params(a), k) {
		t.Fatal("still changed after reset")
	}
}

func TestSlider(t *testing.T) {
	tn, _ := Load()
	for _, k := range tn.Knobs {
		if v := AtFrac(k, 1); v < k.Max-k.Step || v > k.Max+k.Step {
			t.Errorf("%s: AtFrac(1) = %v, max %v", k.Name, v, k.Max)
		}
		if f := Frac(k, k.Min); f != 0 {
			t.Errorf("%s: Frac(min) = %v", k.Name, f)
		}
		_ = Format(k, k.Min)
	}
}
