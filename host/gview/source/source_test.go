package source

import (
	"os"
	"path/filepath"
	"testing"

	"dragster/gview/cdet"
)

// writeLog writes n records of a w x h run; record i has every pixel = i.
// count is what the header claims (0 = run not closed); stale adds one more
// record from an older run (different run tag) after the real ones.
func writeLog(t *testing.T, n, count int, stale bool) string {
	t.Helper()
	const w, h = 8, 4
	hd := cdet.Header{Width: w, Height: h, RecordCount: count, Algo: "edges", Note: "test",
		RunID: 0xBEEF0042, Params: cdet.DefaultParams(), Channels: []string{"speed"}}
	recBytes := cdet.RecordBytes(w * h)

	var b []byte
	b = append(b, cdet.EncodeHeader(&hd)...)
	rec := func(hd *cdet.Header, i int) {
		r := cdet.Record{Seq: uint32(i), TUs: 1_000_000 + uint32(i)*50_000, FrameNo: uint32(100 + i),
			HasPixels: true, Channels: []float32{float32(i) / 10},
			Det: cdet.Result{Found: i%2 == 0, Offset: float32(i), Heading: cdet.NaN32,
				Debug: []cdet.Point{{X: 1.5, Y: 2.25}}}}
		block := make([]byte, recBytes)
		copy(block, cdet.EncodeRecord(hd, &r))
		for k := range w * h {
			block[cdet.TelemetryBytes+k] = byte(i)
		}
		b = append(b, block...)
	}
	for i := range n {
		rec(&hd, i)
	}
	if stale {
		old := hd
		old.RunID = 0x11110001
		rec(&old, n)
	}
	path := filepath.Join(t.TempDir(), "run.log")
	if err := os.WriteFile(path, b, 0o644); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestOpenLog(t *testing.T) {
	s, err := OpenLog(writeLog(t, 5, 5, false))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()

	if s.Count() != 5 || len(s.Warn) != 0 {
		t.Fatalf("count %d warn %v, want 5 and none", s.Count(), s.Warn)
	}
	if w, h := s.Size(); w != 8 || h != 4 || s.Hdr.Algo != "edges" || s.Hdr.Channels[0] != "speed" {
		t.Fatalf("header %+v", s.Hdr)
	}
	r := s.Rec(3)
	if r.Seq != 3 || r.FrameNo != 103 || r.Det.Found || r.Det.Offset != 3 || r.Channels[0] != 0.3 {
		t.Fatalf("record 3 = %+v", r)
	}
	if d := s.Rec(2).Det.Debug; len(d) != 1 || d[0].X != 1.5 || d[0].Y != 2.25 {
		t.Fatalf("debug points %v (stored in 1/16 px)", d)
	}
	if s.TMs(4) != 200 || s.Duration() != 200 {
		t.Fatalf("t of record 4 = %v ms, want 200", s.TMs(4))
	}
	for _, c := range []struct {
		t    float32
		want int
	}{{-5, 0}, {0, 0}, {49, 0}, {50, 1}, {120, 2}, {999, 4}} {
		if got := s.IndexAt(c.t); got != c.want {
			t.Errorf("IndexAt(%v) = %d, want %d", c.t, got, c.want)
		}
	}
	for _, i := range []int{4, 1, 1} {
		px, err := s.Pixels(i)
		if err != nil || len(px) != 32 || px[0] != byte(i) || px[31] != byte(i) {
			t.Fatalf("pixels of %d: %v %v", i, px, err)
		}
	}
}

// A run that crashed: no record count in the header, and leftovers from an
// older run after the last real record. Only the real ones are read.
func TestOpenLogCrashed(t *testing.T) {
	s, err := OpenLog(writeLog(t, 3, 0, true))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if s.Count() != 3 || len(s.Warn) != 1 {
		t.Fatalf("count %d warn %v, want 3 and one warning", s.Count(), s.Warn)
	}
}

func TestOpenNotALog(t *testing.T) {
	path := filepath.Join(t.TempDir(), "x.log")
	os.WriteFile(path, make([]byte, 5000), 0o644)
	if _, err := OpenLog(path); err == nil {
		t.Fatal("opened a file of zeros")
	}
}
