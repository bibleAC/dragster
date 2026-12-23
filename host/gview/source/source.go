// Package source is where the viewer's records come from, behind one set of
// methods (the Go version of host/view/source.c):
//
//	log   a run log from the SD card (lib/runlog/runlog.h). Telemetry of every
//	      record is read at open; pixels are read from the file on demand.
//	live  frames arriving from the Teensy over USB, kept in a ring of the last
//	      cap frames, each with a record the viewer fills in (PC detection,
//	      timing, sharpness). It can be saved as a log.
//	csv   only the robot's metrics CSV, no frames: plots only.
//
// A log can have a metrics CSV attached (AttachCSV): its rows are matched to
// the records by seq, time or row number, and read with CSVValue.
//
// Records are addressed by index 0..Count()-1, oldest first. In live mode the
// oldest frame drops out when the ring is full, so the viewer keeps its
// position as a record Seq (FindSeq), which doesn't change while a frame is
// in the ring.
//
// A Source is not safe for use from several goroutines: the UI goroutine owns it.
package source

import (
	"errors"
	"fmt"
	"io"
	"math"
	"math/rand/v2"
	"os"
	"sort"

	"dragster/gview/cdet"
	"dragster/gview/csvm"
)

type Source struct {
	Path       string
	Hdr        cdet.Header // live: built from the first frame
	Warn       []string    // things the viewer should show but that don't stop it
	Live       bool
	CSVOnly    bool // no log: records are the CSV rows
	TimeIsRows bool // CSVOnly without a time column: times are row numbers

	CSV     *csvm.CSV // metrics, nil if none
	CSVPath string
	csvRow  []int     // CSV row of each record, -1 none
	csvTMs  []float32 // timed CSV next to a log: each row's time on the log's clock, nil otherwise

	f       *os.File      // log only
	recs    []cdet.Record // log/csv: all records; live: the ring
	tMs     []float32     // each record's time since t0, ms (same slots as recs)
	ringPx  []byte        // live: cap frames of pixels
	cap     int           // live ring size
	head    int           // live: ring slot of index 0
	n       int
	t0Us    uint32 // time of the first record ever
	nextSeq uint32 // live: seq of the next pushed frame
	px      []byte // log: pixels of record pxOf
	pxOf    int    // -1: none cached
}

// ---------- log ----------

// OpenLog opens a run log and reads every record's telemetry. A log cut short
// by a crash (no record count, or stale records past the end) is read up to
// its last valid record.
func OpenLog(path string) (*Source, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	s := &Source{Path: path, f: f, pxOf: -1}
	if err := s.load(); err != nil {
		f.Close()
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	return s, nil
}

func (s *Source) load() error {
	block := make([]byte, cdet.HeaderBytes)
	if _, err := io.ReadFull(s.f, block); err != nil {
		return fmt.Errorf("too short for a run log: %w", err)
	}
	h, err := cdet.ParseHeader(block)
	if err != nil {
		return err
	}
	s.Hdr = h
	if !h.ParamsMatch {
		s.Warn = append(s.Warn, "log written by a different linedet.h: its parameters are ignored")
	}

	// How many records: from the header, or from the file size after a crash.
	st, err := s.f.Stat()
	if err != nil {
		return err
	}
	maxN := 0
	if st.Size() > int64(h.HeaderBytes) {
		maxN = int((st.Size() - int64(h.HeaderBytes)) / int64(h.RecordBytes))
	}
	if h.RecordCount != 0 && h.RecordCount < maxN {
		maxN = h.RecordCount
	}
	if maxN == 0 {
		return errors.New("no records")
	}

	// Telemetry of every record; stop at the first one that was never written.
	tel := make([]byte, h.TelemetryBytes)
	for i := range maxN {
		if _, err := s.f.ReadAt(tel, h.RecordOffset(i)); err != nil {
			break
		}
		r, ok := cdet.ParseRecord(&s.Hdr, tel)
		if !ok || r.Seq != uint32(i) {
			break
		}
		s.recs = append(s.recs, r)
	}
	s.n = len(s.recs)
	if s.n == 0 {
		return errors.New("first record is not valid")
	}
	if s.n < maxN {
		s.Warn = append(s.Warn, fmt.Sprintf("%d valid records of %d expected", s.n, maxN))
	}

	// Times relative to the first record; uint32 subtraction survives micros() wrapping.
	s.t0Us = s.recs[0].TUs
	s.tMs = make([]float32, s.n)
	for i, r := range s.recs {
		s.tMs[i] = float32(r.TUs-s.t0Us) / 1000
	}
	return nil
}

// ---------- metrics CSV ----------

// AttachCSV loads a metrics CSV for an open log and matches its rows to the
// records. On error the log stays usable without metrics. The message says
// how many frames were matched, for the viewer to print.
func (s *Source) AttachCSV(path string) (msg string, err error) {
	c, err := csvm.Load(path)
	if err != nil {
		return "", err
	}
	rowOf := make([]int, s.n)
	matched, j := 0, 0
	for i := range s.n {
		r := s.Rec(i)
		row := -1
		switch c.KeyKind {
		case csvm.KeySeq:
			// Rows are usually in order: try the same index first.
			if i < c.Rows && c.Key[i] == float64(r.Seq) {
				row = i
			} else {
				for k := range c.Rows {
					if c.Key[k] == float64(r.Seq) {
						row = k
						break
					}
				}
			}
		case csvm.KeyUs:
			row = nearestRow(c, &j, float64(r.TUs), 50000)
		case csvm.KeyMs:
			row = nearestRow(c, &j, float64(r.TUs)/1000, 50)
		case csvm.KeyNone:
			if i < c.Rows {
				row = i
			}
		}
		rowOf[i] = row
		if row >= 0 {
			matched++
		}
	}

	// Rows with their own time: place them on the log's clock, so metrics
	// logged every frame plot at full rate even if frames were logged less often.
	s.csvTMs = nil
	if c.KeyKind.Timed() {
		t0, toMs := float64(s.t0Us), 1.0/1000
		if c.KeyKind == csvm.KeyMs {
			t0, toMs = float64(s.t0Us)/1000, 1
		}
		s.csvTMs = make([]float32, c.Rows)
		for k := range c.Rows {
			s.csvTMs[k] = float32((c.Key[k] - t0) * toMs)
		}
	}
	s.CSV, s.CSVPath, s.csvRow = c, path, rowOf
	return fmt.Sprintf("%s: %d metrics, %d of %d frames matched by %v",
		path, s.CSVMetrics(), matched, s.n, c.KeyKind), nil
}

// nearestRow is the row whose key is nearest to t, moving forward from *j
// (frames and rows both go forward in time), or -1 if none is within maxDiff.
func nearestRow(c *csvm.CSV, j *int, t, maxDiff float64) int {
	for *j+1 < c.Rows && (math.IsNaN(c.Key[*j+1]) || c.Key[*j+1] <= t) {
		*j++
	}
	best := -1
	for k := *j; k <= *j+1 && k < c.Rows; k++ {
		if !math.IsNaN(c.Key[k]) && (best < 0 || math.Abs(c.Key[k]-t) < math.Abs(c.Key[best]-t)) {
			best = k
		}
	}
	if best >= 0 && math.Abs(c.Key[best]-t) <= maxDiff {
		return best
	}
	return -1
}

// OpenCSV opens a metrics CSV on its own: one record per row, no frames.
func OpenCSV(path string) (*Source, error) {
	c, err := csvm.Load(path)
	if err != nil {
		return nil, err
	}
	if c.Rows == 0 {
		return nil, fmt.Errorf("%s: no rows", path)
	}
	s := &Source{Path: path, CSVOnly: true, CSV: c, CSVPath: path, pxOf: -1, n: c.Rows}
	s.recs = make([]cdet.Record, c.Rows)
	s.tMs = make([]float32, c.Rows)
	s.csvRow = make([]int, c.Rows)
	timed := c.KeyKind.Timed()
	s.TimeIsRows = !timed
	toMs := 1.0
	if c.KeyKind == csvm.KeyUs {
		toMs = 1.0 / 1000
	}
	for i := range c.Rows {
		ms := float64(i)
		if timed && !math.IsNaN(c.Key[i]) && !math.IsNaN(c.Key[0]) {
			ms = (c.Key[i] - c.Key[0]) * toMs
		}
		s.recs[i] = cdet.Record{Seq: uint32(i), TUs: uint32(ms * 1000)}
		s.tMs[i] = float32(ms)
		s.csvRow[i] = i
	}
	return s, nil
}

// CSVMetrics is the number of metric columns (the key column is the time axis, not a metric).
func (s *Source) CSVMetrics() int {
	if s.CSV == nil {
		return 0
	}
	if s.CSV.KeyCol >= 0 {
		return s.CSV.Cols() - 1
	}
	return s.CSV.Cols()
}

// CSVValue is CSV column col for record i, NaN if none.
func (s *Source) CSVValue(i, col int) float32 {
	if s.csvRow == nil || i < 0 || i >= s.n {
		return float32(math.NaN())
	}
	return s.CSV.Get(s.csvRow[i], col) // logs and CSVs aren't rings: i is the slot
}

// CSVTimed reports whether the CSV rows have their own times next to a log
// (then plot them per row with CSVRowTMs, not per record).
func (s *Source) CSVTimed() bool { return s.csvTMs != nil }

// CSVRowTMs is CSV row k's time on the log's clock (only if CSVTimed).
func (s *Source) CSVRowTMs(k int) float32 { return s.csvTMs[k] }

// CSVRowAt is the last CSV row at or before t (ms), -1 if none (only if CSVTimed).
func (s *Source) CSVRowAt(t float32) int {
	if s.csvTMs == nil || len(s.csvTMs) == 0 || t < s.csvTMs[0] {
		return -1
	}
	return sort.Search(len(s.csvTMs), func(k int) bool { return s.csvTMs[k] > t }) - 1
}

// ---------- live ring ----------

// NewLive makes an empty ring for cap live frames. channels names the
// float channels the viewer puts in each record (e.g. "sharpness").
func NewLive(cap int, channels []string) *Source {
	return &Source{Path: "live", Live: true, cap: cap, pxOf: -1,
		Hdr: cdet.Header{Channels: channels, Params: cdet.DefaultParams(), ParamsMatch: true}}
}

// Push adds a live frame: px (w*h bytes) is copied, rec's Seq is filled in.
// When the ring is full the oldest frame is dropped. A different frame size
// empties the ring first.
func (s *Source) Push(px []byte, w, h int, rec cdet.Record) {
	if s.ringPx == nil || w != s.Hdr.Width || h != s.Hdr.Height {
		s.recs = make([]cdet.Record, s.cap)
		s.tMs = make([]float32, s.cap)
		s.ringPx = make([]byte, s.cap*w*h)
		s.n, s.head = 0, 0
		s.Hdr.Width, s.Hdr.Height = w, h
		s.Hdr.PixelBytes = w * h
		s.Hdr.HeaderBytes = cdet.HeaderBytes
		s.Hdr.TelemetryBytes = cdet.TelemetryBytes
		s.Hdr.RecordBytes = cdet.RecordBytes(w * h)
		s.t0Us = rec.TUs
	}
	var slot int
	if s.n < s.cap {
		slot = (s.head + s.n) % s.cap
		s.n++
	} else {
		slot = s.head // overwrite the oldest
		s.head = (s.head + 1) % s.cap
	}
	rec.Seq = s.nextSeq
	rec.HasPixels = true
	s.nextSeq++
	s.recs[slot] = rec
	s.tMs[slot] = float32(rec.TUs-s.t0Us) / 1000
	copy(s.ringPx[slot*s.Hdr.PixelBytes:(slot+1)*s.Hdr.PixelBytes], px)
}

// NextSeq is the seq the next pushed frame will get.
func (s *Source) NextSeq() uint32 { return s.nextSeq }

// ---------- access ----------

func (s *Source) slot(i int) int {
	if s.Live {
		return (s.head + i) % s.cap
	}
	return i
}

func (s *Source) Count() int             { return s.n }
func (s *Source) Rec(i int) *cdet.Record { return &s.recs[s.slot(i)] }
func (s *Source) TMs(i int) float32      { return s.tMs[s.slot(i)] }
func (s *Source) Seq(i int) uint32       { return s.Rec(i).Seq }
func (s *Source) Size() (w, h int)       { return s.Hdr.Width, s.Hdr.Height }

// Duration is the time of the last record, ms (0 if empty).
func (s *Source) Duration() float32 {
	if s.n == 0 {
		return 0
	}
	return s.TMs(s.n - 1)
}

// FindSeq is the index of the record with this seq, clamped to the records.
func (s *Source) FindSeq(seq uint32) int {
	if s.n == 0 {
		return 0
	}
	first := s.Seq(0)
	if seq < first {
		return 0
	}
	return int(min(seq-first, uint32(s.n-1)))
}

// IndexAt is the last record at or before t (ms), clamped to the records.
func (s *Source) IndexAt(t float32) int {
	if s.n == 0 || t <= s.TMs(0) {
		return 0
	}
	// Binary search: times only go forward.
	i := sort.Search(s.n, func(i int) bool { return s.TMs(i) > t }) - 1
	return max(i, 0)
}

// Pixels of record i (w*h grayscale bytes), or nil if it has none. The slice
// is reused: it is valid until the next call or Push, so copy it to keep it.
func (s *Source) Pixels(i int) ([]byte, error) {
	if i < 0 || i >= s.n || s.Hdr.PixelBytes == 0 || !s.Rec(i).HasPixels {
		return nil, nil
	}
	pb := s.Hdr.PixelBytes
	if s.Live {
		sl := s.slot(i)
		return s.ringPx[sl*pb : (sl+1)*pb], nil
	}
	if s.pxOf == i {
		return s.px, nil
	}
	if s.px == nil {
		s.px = make([]byte, pb)
	}
	off := s.Hdr.RecordOffset(i) + int64(s.Hdr.TelemetryBytes)
	if _, err := s.f.ReadAt(s.px, off); err != nil {
		s.pxOf = -1
		return nil, fmt.Errorf("record %d pixels: %w", i, err) // cut off at the end of a crashed run
	}
	s.pxOf = i
	return s.px, nil
}

// Dropped is the number of camera frames dropped over the whole source.
func (s *Source) Dropped() uint32 {
	if s.n == 0 {
		return 0
	}
	return s.Rec(s.n-1).Dropped - s.Rec(0).Dropped
}

// ---------- save ----------

// SaveOpts overrides header fields when saving; empty/nil keeps the source's.
type SaveOpts struct {
	Algo   *string
	Params *cdet.Params
	Note   string
}

// Save writes records first..last (inclusive) as a run log of their own.
// Live: put the algorithm and parameters used in opts.
func (s *Source) Save(path string, first, last int, opts SaveOpts) (err error) {
	if s.n == 0 || first < 0 || last >= s.n || first > last {
		return fmt.Errorf("save %s: no records in %d..%d", path, first, last)
	}
	if s.CSVOnly {
		return errors.New("a CSV on its own has no frames to save")
	}
	hd := s.Hdr
	hd.RecordCount = last - first + 1
	if s.Live || hd.RunID == 0 {
		hd.RunID = rand.Uint32() | 1
	}
	if opts.Algo != nil {
		hd.Algo = *opts.Algo
	}
	if opts.Params != nil {
		hd.Params = *opts.Params
	}
	if opts.Note != "" {
		hd.Note = opts.Note
	}

	f, err := os.Create(path)
	if err != nil {
		return err
	}
	defer func() {
		if cerr := f.Close(); err == nil {
			err = cerr
		}
	}()
	if _, err := f.Write(cdet.EncodeHeader(&hd)); err != nil {
		return err
	}
	block := make([]byte, cdet.RecordBytes(hd.PixelBytes))
	for i := first; i <= last; i++ {
		clear(block)
		r := *s.Rec(i)
		r.Seq = uint32(i - first) // a log counts from 0
		px, _ := s.Pixels(i)
		r.HasPixels = px != nil
		copy(block, cdet.EncodeRecord(&hd, &r))
		copy(block[hd.TelemetryBytes:], px)
		if _, err := f.Write(block); err != nil {
			return err
		}
	}
	return nil
}

// Close closes the log file (nothing to do for live and csv sources).
func (s *Source) Close() error {
	if s.f == nil {
		return nil
	}
	return s.f.Close()
}

// ---------- frame helpers ----------

// Sharpness of a frame (focus meter): sum of squared differences between
// horizontal neighbours. Higher is sharper.
func Sharpness(px []byte, w, h int) float32 {
	var sum uint64
	for y := range h {
		row := px[y*w : (y+1)*w]
		for x := 0; x+1 < w; x++ {
			d := int(row[x+1]) - int(row[x])
			sum += uint64(d * d)
		}
	}
	return float32(sum)
}

// WritePGM saves a grayscale frame as a binary PGM (P5), like lib/pgm.
func WritePGM(path string, px []byte, w, h int) (err error) {
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	defer func() {
		if cerr := f.Close(); err == nil {
			err = cerr
		}
	}()
	if _, err := fmt.Fprintf(f, "P5\n%d %d\n255\n", w, h); err != nil {
		return err
	}
	_, err = f.Write(px[:w*h])
	return err
}
