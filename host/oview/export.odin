package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import sdl "vendor:sdl3"

Export :: struct {
	on:        bool,
	first:     int,
	last:      int,
	cur:       int,
	first_seq: u32,
	rect:      sdl.Rect,
	process:   os.Process,
	pipe:      ^os.File,
	buf:       []u8,
	warned:    bool,
	out:       string,
	written:   int,
	failed:    bool,
}

ensure_dir :: proc(dir: string) -> bool {
	if os.is_dir(dir) {
		return true
	}
	err := os.make_directory(dir)
	if err != nil {
		fmt.eprintln(dir, err)
		return false
	}
	return true
}

stem :: proc(path: string) -> string {
	slash := strings.last_index_byte(path, '/')
	dot := strings.last_index_byte(path, '.')
	return dot >= 0 && dot > slash ? path[:dot] : path
}

base_name :: proc(path: string) -> string {
	b := path[strings.last_index_byte(path, '/') + 1:]
	dot := strings.index_byte(b, '.')
	return dot >= 0 ? b[:dot] : b
}

next_free_name :: proc(dir, base, ext: string) -> string {
	for i in 0 ..< 1000 {
		name := fmt.tprintf("%s/%s_%03d%s", dir, base, i, ext)
		if os.exists(name) == false {
			return name
		}
	}
	return fmt.tprintf("%s/%s_999%s", dir, base, ext)
}

pgm_write :: proc(path: string, img: []u8, w, h: int) -> bool {
	f, err := os.create(path)
	if err != nil {
		fmt.eprintln(path, err)
		return false
	}
	defer os.close(f)
	_, err = os.write_string(f, fmt.tprintf("P5\n%d %d\n255\n", w, h))
	if err == nil {
		_, err = os.write(f, img[:w * h])
	}
	if err != nil {
		fmt.eprintln(path, err)
		return false
	}
	return true
}

@(private = "file")
have_ffmpeg :: proc() -> bool {
	desc := os.Process_Desc {
		command = []string{"sh", "-c", "command -v ffmpeg"},
	}
	state, out, errs, err := os.process_exec(desc, context.temp_allocator)
	_, _ = out, errs
	return err == nil && state.exit_code == 0
}

export_start :: proc(x: ^Export, base: string, first, last: int, first_seq: u32, rect: sdl.Rect, fps: f32) -> bool {
	x^ = {}
	if ensure_dir("exports") == false {
		return false
	}
	rc := rect
	rc.w &~= 1
	rc.h &~= 1
	if rc.w < 16 || rc.h < 16 {
		return false
	}
	x.rect = rc
	x.first = first
	x.last = last
	x.cur = first
	x.first_seq = first_seq
	rate := clamp(fps, 1, 240)

	if have_ffmpeg() {
		x.out = strings.clone(next_free_name("exports", base, ".mp4"))
		r, w, perr := os.pipe()
		if perr != nil {
			fmt.eprintln("pipe:", perr)
			return false
		}
		desc := os.Process_Desc {
			command = []string {
				"ffmpeg",
				"-loglevel",
				"error",
				"-y",
				"-f",
				"rawvideo",
				"-pix_fmt",
				"rgba",
				"-s",
				fmt.tprintf("%dx%d", rc.w, rc.h),
				"-framerate",
				fmt.tprintf("%.3f", rate),
				"-i",
				"-",
				"-c:v",
				"libx264",
				"-pix_fmt",
				"yuv420p",
				"-crf",
				"18",
				"-movflags",
				"+faststart",
				x.out,
			},
			stdin  = r,
			stdout = os.stdout,
			stderr = os.stderr,
		}
		p, err := os.process_start(desc)
		os.close(r)
		if err != nil {
			fmt.eprintln("ffmpeg:", err)
			os.close(w)
			delete(x.out)
			return false
		}
		x.process = p
		x.pipe = w
		x.buf = make([]u8, int(rc.w) * int(rc.h) * 4)
	} else {
		x.out = strings.clone(next_free_name("exports", base, ""))
		if ensure_dir(x.out) == false {
			delete(x.out)
			return false
		}
		fmt.eprintfln("ffmpeg not found: writing BMP frames to %s/", x.out)
	}
	x.on = true
	fmt.printfln("exporting %d frames (%dx%d, %.1f fps) to %s ...", last - first + 1, rc.w, rc.h, rate, x.out)
	return true
}

export_frame :: proc(x: ^Export, r: ^sdl.Renderer) -> bool {
	shot := sdl.RenderReadPixels(r, &x.rect)
	if shot == nil {
		fmt.eprintln("RenderReadPixels:", sdl.GetError())
		return false
	}
	defer sdl.DestroySurface(shot)
	ok: bool
	if x.pipe != nil {
		rgba := sdl.ConvertSurface(shot, .RGBA32)
		if rgba == nil {
			return false
		}
		defer sdl.DestroySurface(rgba)
		if (rgba.w != x.rect.w || rgba.h != x.rect.h) && x.warned == false {
			fmt.eprintfln(
				"export: read back %dx%d of %dx%d at (%d,%d); padding with black",
				rgba.w,
				rgba.h,
				x.rect.w,
				x.rect.h,
				x.rect.x,
				x.rect.y,
			)
			x.warned = true
		}
		row := int(x.rect.w) * 4
		mem.zero_slice(x.buf)
		cw, ch := int(min(rgba.w, x.rect.w)), int(min(rgba.h, x.rect.h))
		src := ([^]u8)(rgba.pixels)
		for y in 0 ..< ch {
			copy(x.buf[y * row:][:cw * 4], src[y * int(rgba.pitch):][:cw * 4])
		}
		_, err := os.write(x.pipe, x.buf)
		ok = err == nil
	} else {
		name := fmt.tprintf("%s/frame_%05d.bmp", x.out, x.written)
		ok = sdl.SaveBMP(shot, strings.clone_to_cstring(name, context.temp_allocator))
		if ok == false {
			fmt.eprintln(name, sdl.GetError())
		}
	}
	if ok {
		x.written += 1
	}
	return ok
}

export_finish :: proc(x: ^Export, cancelled: bool) {
	if x.on == false {
		return
	}
	x.on = false
	ok := x.failed == false
	if x.pipe != nil {
		os.close(x.pipe)
		state, err := os.process_wait(x.process)
		ok = ok && err == nil && state.exit_code == 0
	}
	x.pipe = nil
	delete(x.buf)
	x.buf = nil
	switch {
	case cancelled:
		fmt.printfln("export cancelled: %s (%d frames)", x.out, x.written)
	case ok:
		fmt.printfln("exported %s (%d frames)", x.out, x.written)
	case:
		fmt.eprintfln("export to %s failed", x.out)
	}
	delete(x.out)
	x.out = ""
}

Stats :: struct {
	on:          bool,
	t0:          u64,
	n:           int,
	build:       u64,
	present:     u64,
	max_build:   u64,
	max_present: u64,
}

stats_add :: proc(s: ^Stats, build, present: u64) {
	if s.on == false {
		return
	}
	s.n += 1
	s.build += build
	s.present += present
	s.max_build = max(s.max_build, build)
	s.max_present = max(s.max_present, present)
	now := sdl.GetTicksNS()
	if now - s.t0 < 2_000_000_000 {
		return
	}
	el := f64(now - s.t0) / 1e9
	fmt.printfln(
		"%5.1f fps  build avg %5.2f max %5.2f ms  present avg %5.2f max %5.2f ms",
		f64(s.n) / el,
		f64(s.build) / 1e6 / f64(s.n),
		f64(s.max_build) / 1e6,
		f64(s.present) / 1e6 / f64(s.n),
		f64(s.max_present) / 1e6,
	)
	s^ = {
		on = true,
		t0 = now,
	}
}
