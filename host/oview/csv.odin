package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"

CSV_NAME_LEN :: 32
CSV_MAX_COLS :: 256

Csv_Key :: enum {
	None,
	Seq,
	Us,
	Ms,
}

Csv :: struct {
	cols, rows: int,
	name:       [dynamic]string,
	v:          [dynamic]f32,
	key:        [dynamic]f64,
	key_col:    int,
	key_kind:   Csv_Key,
}

@(private = "file")
detect_sep :: proc(s: string) -> (best: u8) {
	best = ','
	best_n := 0
	for sep in ([]u8{',', ';', '\t'}) {
		n := strings.count(s, string([]u8{sep}))
		if n > best_n {
			best_n = n
			best = sep
		}
	}
	return
}

@(private = "file")
clean_field :: proc(field: string) -> string {
	f := strings.trim_space(field)
	if len(f) >= 2 && (f[0] == '"' || f[0] == '\'') && f[len(f) - 1] == f[0] {
		f = f[1:len(f) - 1]
	}
	return f
}

@(private = "file")
skip_line :: proc(s: string) -> bool {
	t := strings.trim_left_space(s)
	return len(t) == 0 || t[0] == '#'
}

@(private = "file")
key_kind :: proc(name: string) -> Csv_Key {
	for k in ([]string{"seq", "record", "frame_idx", "index"}) {
		if strings.equal_fold(name, k) {
			return .Seq
		}
	}
	for k in ([]string{"t_us", "micros", "time_us"}) {
		if strings.equal_fold(name, k) {
			return .Us
		}
	}
	for k in ([]string{"t_ms", "millis", "time_ms"}) {
		if strings.equal_fold(name, k) {
			return .Ms
		}
	}
	return .None
}

csv_load :: proc(c: ^Csv, path: string) -> (ok: bool) {
	c^ = {}
	c.key_col = -1
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return false
	}
	defer delete(data)

	content := string(data)
	sep_s := ","
	have_header := false
	for raw in strings.split_lines_iterator(&content) {
		l := strings.trim_right(raw, "\r")
		if skip_line(l) {
			continue
		}
		if have_header == false {
			sep_s = strings.clone(string([]u8{detect_sep(l)}), context.temp_allocator)
			fields := strings.split(l, sep_s, context.temp_allocator)
			for field in fields {
				if c.cols >= CSV_MAX_COLS {
					break
				}
				f := clean_field(field)
				nm := len(f) > 0 ? f : "?"
				append(&c.name, strings.clone(nm[:min(len(nm), CSV_NAME_LEN - 1)]))
				if c.key_col < 0 && key_kind(f) != .None {
					c.key_col = c.cols
					c.key_kind = key_kind(f)
				}
				c.cols += 1
			}
			have_header = c.cols > 0
			if have_header == false {
				break
			}
			continue
		}

		fields := strings.split(l, sep_s, context.temp_allocator)
		key := math.nan_f64()
		for col in 0 ..< c.cols {
			v := math.nan_f32()
			if col < len(fields) {
				d, parsed := strconv.parse_f64(clean_field(fields[col]))
				if parsed {
					v = f32(d)
					if col == c.key_col {
						key = d
					}
				}
			}
			append(&c.v, v)
		}
		append(&c.key, key)
		c.rows += 1
	}
	if have_header == false {
		fmt.eprintln(path, "could not read the CSV")
		csv_free(c)
		return false
	}
	return true
}

csv_free :: proc(c: ^Csv) {
	for n in c.name {
		delete(n)
	}
	delete(c.name)
	delete(c.v)
	delete(c.key)
	c^ = {}
	c.key_col = -1
}

csv_get :: proc(c: ^Csv, row, col: int) -> f32 {
	if row < 0 || row >= c.rows || col < 0 || col >= c.cols {
		return math.nan_f32()
	}
	return c.v[row * c.cols + col]
}
