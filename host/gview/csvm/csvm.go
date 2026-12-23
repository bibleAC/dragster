// Package csvm reads the robot's metrics CSV: whatever the firmware decides
// to track, one row per frame, next to the run log (run_0007.log +
// run_0007.csv). The viewer plots every numeric column it finds. It is the
// Go version of host/view/csv.c and reads the same files:
//
//		seq,t_us,steer,motor_l,motor_r,battery     <- header: the metric names
//		0,4210335,0.12,140,128,7.91
//		1,4217280,0.10,141,130,7.91
//
//	  - The separator is detected from the header: ',', ';' or tab.
//	  - Lines starting with '#' and empty lines are skipped.
//	  - Empty fields, "nan" or text that isn't a number read as "no value" (NaN).
//	  - A key column, if present, ties each row to a frame of the log:
//	    seq / record / frame_idx / index   the record number in the log
//	    t_us / micros / time_us            micros(), matched to the frame's t_us
//	    t_ms / millis / time_ms            millis(), matched to the frame's t_us / 1000
//	    Without one, row i belongs to record i.
package csvm

import (
	"bufio"
	"errors"
	"fmt"
	"math"
	"os"
	"strconv"
	"strings"
)

// KeyKind says what the key column holds.
type KeyKind int

const (
	KeyNone KeyKind = iota // no key column: row i is record i
	KeySeq                 // record numbers
	KeyUs                  // micros()
	KeyMs                  // millis()
)

func (k KeyKind) String() string {
	return [...]string{"row number", "seq", "t_us", "t_ms"}[k]
}

// Timed reports whether the key is a time (rows have their own clock).
func (k KeyKind) Timed() bool { return k == KeyUs || k == KeyMs }

const maxCols = 256

// CSV is a loaded metrics file.
type CSV struct {
	Names   []string  // column names, from the header
	Rows    int       // data rows
	Key     []float64 // each row's key value, NaN if none (float64: micros don't fit a float32)
	KeyCol  int       // -1: no key column
	KeyKind KeyKind
	v       []float32 // Rows * Cols values, NaN = none
}

// Cols is the number of columns, the key column included.
func (c *CSV) Cols() int { return len(c.Names) }

// Get is the value at row, col; NaN if there is none or it is out of range.
func (c *CSV) Get(row, col int) float32 {
	if row < 0 || row >= c.Rows || col < 0 || col >= c.Cols() {
		return float32(math.NaN())
	}
	return c.v[row*c.Cols()+col]
}

// Numeric reports whether a column has at least one number (text-only
// columns, like a state name, aren't plotted).
func (c *CSV) Numeric(col int) bool {
	for r := range c.Rows {
		if v := c.Get(r, col); v == v { // v != v only for NaN
			return true
		}
	}
	return false
}

// Load reads a metrics CSV.
func Load(path string) (*CSV, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	c := &CSV{KeyCol: -1}
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 1024*1024) // long lines: up to 256 columns
	sep := byte(',')
	header := false
	for sc.Scan() {
		line := strings.TrimRight(sc.Text(), "\r")
		if skipLine(line) {
			continue
		}
		if !header {
			// The first line that isn't empty or a comment: the metric names.
			sep = detectSep(line)
			for _, name := range splitFields(line, sep) {
				if len(c.Names) == maxCols {
					break
				}
				if name == "" {
					name = "?"
				}
				if c.KeyCol < 0 && keyKind(name) != KeyNone {
					c.KeyCol = len(c.Names)
					c.KeyKind = keyKind(name)
				}
				c.Names = append(c.Names, name)
			}
			header = true
			continue
		}
		fields := splitFields(line, sep)
		key := math.NaN()
		for col := range c.Cols() {
			v := float32(math.NaN())
			if col < len(fields) {
				if d, err := strconv.ParseFloat(fields[col], 64); err == nil {
					v = float32(d)
					if col == c.KeyCol {
						key = d
					}
				}
			}
			c.v = append(c.v, v)
		}
		c.Key = append(c.Key, key)
		c.Rows++
	}
	if err := sc.Err(); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	if len(c.Names) == 0 {
		return nil, fmt.Errorf("%s: %w", path, errors.New("no header line"))
	}
	return c, nil
}

// detectSep is the separator that splits the header into the most fields.
func detectSep(line string) byte {
	best, bestN := byte(','), 0
	for _, s := range []byte{',', ';', '\t'} {
		if n := strings.Count(line, string(s)); n > bestN {
			best, bestN = s, n
		}
	}
	return best
}

// splitFields splits a line and trims spaces and matching quotes from each field.
func splitFields(line string, sep byte) []string {
	fields := strings.Split(line, string(sep))
	for i, f := range fields {
		f = strings.TrimSpace(f)
		if n := len(f); n >= 2 && (f[0] == '"' || f[0] == '\'') && f[n-1] == f[0] {
			f = f[1 : n-1]
		}
		fields[i] = f
	}
	return fields
}

func skipLine(line string) bool {
	t := strings.TrimSpace(line)
	return t == "" || t[0] == '#'
}

func keyKind(name string) KeyKind {
	switch strings.ToLower(name) {
	case "seq", "record", "frame_idx", "index":
		return KeySeq
	case "t_us", "micros", "time_us":
		return KeyUs
	case "t_ms", "millis", "time_ms":
		return KeyMs
	}
	return KeyNone
}
