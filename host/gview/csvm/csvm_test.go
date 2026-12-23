package csvm

import (
	"math"
	"os"
	"path/filepath"
	"testing"
)

func write(t *testing.T, text string) string {
	p := filepath.Join(t.TempDir(), "m.csv")
	if err := os.WriteFile(p, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestLoad(t *testing.T) {
	p := write(t, "# made by the robot\n\nseq ; t_us; steer;\"state\"\r\n0;4210335;0.12;run\n\n1;4217280;;run\n# pause\n2;4224000;nan;stop\n")
	c, err := Load(p)
	if err != nil {
		t.Fatal(err)
	}
	if c.Cols() != 4 || c.Rows != 3 || c.Names[3] != "state" {
		t.Fatalf("cols %d rows %d names %q", c.Cols(), c.Rows, c.Names)
	}
	if c.KeyCol != 0 || c.KeyKind != KeySeq {
		t.Fatalf("key col %d kind %v", c.KeyCol, c.KeyKind)
	}
	if c.Get(0, 2) != 0.12 || !math.IsNaN(float64(c.Get(1, 2))) || !math.IsNaN(float64(c.Get(2, 2))) {
		t.Fatalf("steer: %v %v %v", c.Get(0, 2), c.Get(1, 2), c.Get(2, 2))
	}
	if c.Key[1] != 1 || c.Numeric(3) || !c.Numeric(2) {
		t.Fatal("key / numeric wrong")
	}
	if !math.IsNaN(float64(c.Get(9, 0))) {
		t.Fatal("out of range should be NaN")
	}
}

func TestTimeKey(t *testing.T) {
	c, err := Load(write(t, "speed\tT_MS\n1.5\t100\n2.5\t110\n"))
	if err != nil {
		t.Fatal(err)
	}
	if c.KeyCol != 1 || c.KeyKind != KeyMs || !c.KeyKind.Timed() || c.Key[1] != 110 {
		t.Fatalf("key col %d kind %v", c.KeyCol, c.KeyKind)
	}
}
