package source

import (
	"math"
	"os"
	"path/filepath"
	"testing"

	"dragster/gview/cdet"
)

// The ring keeps the newest cap frames, oldest first, and seqs keep counting.
func TestLiveRing(t *testing.T) {
	s := NewLive(3, []string{"sharpness"})
	px := make([]byte, 4)
	for i := range 5 {
		px[0] = byte(i)
		s.Push(px, 2, 2, cdet.Record{TUs: 1000 + uint32(i)*10_000, Channels: []float32{float32(i)}})
	}
	if s.Count() != 3 || s.Seq(0) != 2 || s.Seq(2) != 4 || s.NextSeq() != 5 {
		t.Fatalf("count %d seqs %d..%d", s.Count(), s.Seq(0), s.Seq(2))
	}
	if p, _ := s.Pixels(0); p[0] != 2 {
		t.Fatalf("oldest pixels %v", p)
	}
	if s.TMs(2) != 40 || s.IndexAt(25) != 0 || s.IndexAt(31) != 1 || s.FindSeq(4) != 2 || s.FindSeq(0) != 0 {
		t.Fatalf("times %v %v %v", s.TMs(0), s.TMs(2), s.IndexAt(31))
	}
	// A new frame size starts over.
	s.Push(make([]byte, 9), 3, 3, cdet.Record{TUs: 99})
	if s.Count() != 1 || s.Seq(0) != 5 {
		t.Fatalf("after resize count %d seq %d", s.Count(), s.Seq(0))
	}

	// Saved, it reads back as a log counting from 0.
	path := filepath.Join(t.TempDir(), "live.log")
	s2 := NewLive(10, []string{"sharpness"})
	for i := range 4 {
		px[0] = byte(10 + i)
		s2.Push(px, 2, 2, cdet.Record{TUs: uint32(i) * 7000, Channels: []float32{1.5}})
	}
	algo, p := "edges", cdet.DefaultParams()
	if err := s2.Save(path, 1, 3, SaveOpts{Algo: &algo, Params: &p, Note: "recorded live"}); err != nil {
		t.Fatal(err)
	}
	l, err := OpenLog(path)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	if l.Count() != 3 || l.Hdr.Algo != "edges" || l.Hdr.Note != "recorded live" || l.Rec(2).Seq != 2 ||
		l.Hdr.Channels[0] != "sharpness" || l.Rec(0).Channels[0] != 1.5 || l.TMs(2) != 14 {
		t.Fatalf("saved log: %+v / %+v", l.Hdr, *l.Rec(2))
	}
	if q, _ := l.Pixels(0); q[0] != 11 {
		t.Fatalf("saved pixels %v", q)
	}
}

func TestAttachCSV(t *testing.T) {
	s, err := OpenLog(writeLog(t, 5, 5, false)) // records every 50 ms from t_us 1_000_000
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	dir := t.TempDir()

	// Timed: rows every 10 ms, plotted on their own times.
	csv := "t_us,speed\n"
	for k := range 25 {
		csv += itoa(1_000_000+k*10_000) + "," + itoa(k) + "\n"
	}
	p := filepath.Join(dir, "a.csv")
	os.WriteFile(p, []byte(csv), 0o644)
	msg, err := s.AttachCSV(p)
	if err != nil {
		t.Fatal(err)
	}
	t.Log(msg)
	if !s.CSVTimed() || s.CSVValue(2, 1) != 10 || s.CSVRowTMs(3) != 30 || s.CSVRowAt(35) != 3 || s.CSVRowAt(-1) != -1 {
		t.Fatalf("timed: %v %v %v", s.CSVValue(2, 1), s.CSVRowTMs(3), s.CSVRowAt(35))
	}

	// By seq, one row missing.
	p = filepath.Join(dir, "b.csv")
	os.WriteFile(p, []byte("seq;x\n0;5\n1;6\n3;8\n"), 0o644)
	if _, err := s.AttachCSV(p); err != nil {
		t.Fatal(err)
	}
	if s.CSVTimed() || s.CSVValue(3, 1) != 8 || !math.IsNaN(float64(s.CSVValue(2, 1))) || s.CSVMetrics() != 1 {
		t.Fatalf("seq: %v %v", s.CSVValue(3, 1), s.CSVValue(2, 1))
	}
}

func TestOpenCSV(t *testing.T) {
	p := filepath.Join(t.TempDir(), "m.csv")
	os.WriteFile(p, []byte("t_ms,a\n100,1\n110,2\n130,3\n"), 0o644)
	s, err := OpenCSV(p)
	if err != nil {
		t.Fatal(err)
	}
	if s.Count() != 3 || s.TMs(2) != 30 || s.TimeIsRows || s.CSVValue(1, 1) != 2 {
		t.Fatalf("count %d t %v", s.Count(), s.TMs(2))
	}
	if px, _ := s.Pixels(0); px != nil {
		t.Fatal("a CSV has no pixels")
	}
}

func TestSharpness(t *testing.T) {
	if got := Sharpness([]byte{0, 2, 2, 5, 1, 1}, 3, 2); got != 4+16 {
		t.Fatalf("sharpness %v", got)
	}
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	var b []byte
	for ; i > 0; i /= 10 {
		b = append([]byte{byte('0' + i%10)}, b...)
	}
	return string(b)
}
