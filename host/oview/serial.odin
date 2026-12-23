package main

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import sdl "vendor:sdl3"

FRAME_MAX_DIM :: 4096
MAX_SKIP :: 1 << 20
TIMEOUT_MS :: 1000
CAM_POLL_MS :: 250
CAM_TIMEOUT_MS :: 200

Frame :: struct {
	w, h:   int,
	pixels: [dynamic]u8,
}

frame_free :: proc(f: ^Frame) {
	delete(f.pixels)
	f^ = {}
}

serial_open :: proc(path: string, quiet: bool) -> posix.FD {
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	fd := posix.open(cpath, {.RDWR, .NOCTTY})
	if fd == -1 {
		if quiet == false {
			fmt.eprintln(path, posix.strerror(posix.errno()))
		}
		return -1
	}
	tio: posix.termios
	if posix.tcgetattr(fd, &tio) != .OK {
		posix.close(fd)
		return -1
	}
	iflag := transmute(posix.tcflag_t)tio.c_iflag
	oflag := transmute(posix.tcflag_t)tio.c_oflag
	lflag := transmute(posix.tcflag_t)tio.c_lflag
	cflag := transmute(posix.tcflag_t)tio.c_cflag
	iflag &~= 0o1 | 0o2 | 0o10 | 0o40 | 0o100 | 0o200 | 0o400 | 0o2000
	oflag &~= 0o1
	lflag &~= 0o1 | 0o2 | 0o10 | 0o100 | 0o100000
	cflag &~= 0o60 | 0o400
	cflag |= 0o60
	tio.c_iflag = transmute(posix.CInput_Flags)iflag
	tio.c_oflag = transmute(posix.COutput_Flags)oflag
	tio.c_lflag = transmute(posix.CLocal_Flags)lflag
	tio.c_cflag = transmute(posix.CControl_Flags)cflag
	tio.c_cc[.VMIN] = 1
	tio.c_cc[.VTIME] = 0
	if posix.tcsetattr(fd, .TCSANOW, &tio) != .OK || posix.tcflush(fd, .TCIOFLUSH) != .OK {
		posix.close(fd)
		return -1
	}
	return fd
}

serial_read_all :: proc(fd: posix.FD, buf: []u8, timeout_ms: int) -> bool {
	got := 0
	for got < len(buf) {
		pfd := posix.pollfd {
			fd     = fd,
			events = {.IN},
		}
		pr := posix.poll(&pfd, 1, c.int(timeout_ms))
		if pr == 0 {
			return false
		}
		if pr == -1 {
			if posix.errno() == .EINTR {
				continue
			}
			return false
		}
		rest := buf[got:]
		n := posix.read(fd, raw_data(rest), c.size_t(len(rest)))
		if n > 0 {
			got += int(n)
		} else if n == 0 {
			return false
		} else if posix.errno() != .EINTR {
			return false
		}
	}
	return true
}

@(private = "file")
find_magic :: proc(fd: posix.FD, magic: string, timeout_ms: int) -> bool {
	window: [4]u8
	seen := 0
	for _ in 0 ..< MAX_SKIP {
		ch: [1]u8
		if serial_read_all(fd, ch[:], timeout_ms) == false {
			return false
		}
		window[0], window[1], window[2], window[3] = window[1], window[2], window[3], ch[0]
		seen = min(seen + 1, 4)
		if seen == 4 && string(window[:]) == magic {
			return true
		}
	}
	return false
}

@(private = "file")
write_all :: proc(fd: posix.FD, b: []u8) -> bool {
	return posix.write(fd, raw_data(b), c.size_t(len(b))) == c.ssize_t(len(b))
}

serial_get_frame :: proc(fd: posix.FD, f: ^Frame, timeout_ms: int) -> (ok: bool, err: string) {
	cmd := [1]u8{'c'}
	if write_all(fd, cmd[:]) == false {
		return false, "write failed (Teensy disconnected?)"
	}
	if find_magic(fd, "FRM1", timeout_ms) == false {
		return false, "no frame received (no \"FRM1\" from the Teensy)"
	}
	hdr: [8]u8
	if serial_read_all(fd, hdr[:], timeout_ms) == false {
		return false, "frame header incomplete"
	}
	w := int(hdr[0]) | int(hdr[1]) << 8
	h := int(hdr[2]) | int(hdr[3]) << 8
	n := int(hdr[4]) | int(hdr[5]) << 8 | int(hdr[6]) << 16 | int(hdr[7]) << 24
	if w == 0 || h == 0 || w > FRAME_MAX_DIM || h > FRAME_MAX_DIM || n != w * h {
		return false, "bad frame header"
	}
	resize(&f.pixels, n)
	if serial_read_all(fd, f.pixels[:], timeout_ms) == false {
		return false, "frame data incomplete"
	}
	f.w = w
	f.h = h
	return true, ""
}

serial_reg :: proc(fd: posix.FD, write_it: bool, reg, val_in: u8, timeout_ms: int) -> (val: u8, ok: bool, err: string) {
	cmd := [3]u8{write_it ? 'w' : 'r', reg, val_in}
	if write_all(fd, cmd[:write_it ? 3 : 2]) == false {
		return 0, false, "write failed (Teensy disconnected?)"
	}
	if find_magic(fd, "REG1", timeout_ms) == false {
		return 0, false, "no answer (firmware without camera control?)"
	}
	rep: [3]u8
	if serial_read_all(fd, rep[:], timeout_ms) == false {
		return 0, false, "register answer incomplete"
	}
	if rep[0] != reg {
		return 0, false, "answer for another register"
	}
	if rep[2] == 0 {
		return rep[1], false, write_it ? "register refused or bus error" : "bus error"
	}
	return rep[1], true, ""
}

Shared :: struct {
	port:      string,
	running:   bool,
	lock:      sync.Mutex,
	latest:    Frame,
	fresh:     bool,
	status:    string,
	cam_on:    bool,
	cam_ops:   [CAM_MAX_OPS]Cam_Op,
	n_cam_ops: int,
	cam_reg:   [256]u8,
	cam_have:  [256]bool,
	cam_err:   string,
}

@(private = "file")
set_status :: proc(s: ^Shared, msg: string) {
	sync.guard(&s.lock)
	s.status = msg
}

@(private = "file")
cam_exchange :: proc(s: ^Shared, fd: posix.FD, last_poll: ^u64) {
	ops: [CAM_MAX_OPS]Cam_Op
	n_ops: int
	on: bool
	{
		sync.guard(&s.lock)
		n_ops = s.n_cam_ops
		on = s.cam_on && len(s.cam_err) == 0
		ops = s.cam_ops
		s.n_cam_ops = 0
	}
	if on == false && n_ops == 0 {
		return
	}

	got: [256]u8
	have: [256]bool
	err := ""
	for i in 0 ..< n_ops {
		if len(err) > 0 {
			break
		}
		v, ok, e := serial_reg(fd, true, ops[i].reg, ops[i].val, CAM_TIMEOUT_MS)
		if ok {
			got[ops[i].reg] = v
			have[ops[i].reg] = true
		} else {
			err = e
		}
	}
	now := sdl.GetTicks()
	if on && len(err) == 0 && now - last_poll^ >= CAM_POLL_MS {
		last_poll^ = now
		for reg in CAM_POLL_REGS {
			v, ok, e := serial_reg(fd, false, reg, 0, CAM_TIMEOUT_MS)
			if ok == false {
				err = e
				break
			}
			got[reg] = v
			have[reg] = true
		}
	}
	if len(err) > 0 {
		posix.tcflush(fd, .TCIFLUSH)
	}

	sync.guard(&s.lock)
	for reg in 0 ..< 256 {
		if have[reg] == false {
			continue
		}
		pending := false
		for i in 0 ..< s.n_cam_ops {
			if int(s.cam_ops[i].reg) == reg {
				pending = true
			}
		}
		if pending {
			continue
		}
		s.cam_reg[reg] = got[reg]
		s.cam_have[reg] = true
	}
	if len(err) > 0 {
		s.cam_err = err
	}
}

serial_thread :: proc(s: ^Shared) {
	buf: Frame
	defer frame_free(&buf)
	fd: posix.FD = -1
	cam_poll: u64 = 0
	waiting := fmt.aprintf("waiting for %s ...", s.port)
	defer delete(waiting)
	streaming := fmt.aprintf("streaming from %s", s.port)
	defer delete(streaming)

	for sync.atomic_load(&s.running) {
		if fd == -1 {
			fd = serial_open(s.port, true)
			free_all(context.temp_allocator)
			if fd == -1 {
				set_status(s, waiting)
				sdl.Delay(500)
				continue
			}
			set_status(s, "connected")
			sync.guard(&s.lock)
			s.cam_have = {}
			s.cam_err = ""
		}

		ok, err := serial_get_frame(fd, &buf, TIMEOUT_MS)
		if ok == false {
			set_status(s, err)
			posix.close(fd)
			fd = -1
			sdl.Delay(200)
			continue
		}

		{
			sync.guard(&s.lock)
			s.latest, buf = buf, s.latest
			s.fresh = true
			s.status = streaming
		}

		cam_exchange(s, fd, &cam_poll)
	}
	if fd != -1 {
		posix.close(fd)
	}
}

serial_start :: proc(s: ^Shared) -> ^thread.Thread {
	sync.atomic_store(&s.running, true)
	return thread.create_and_start_with_poly_data(s, serial_thread)
}

serial_stop :: proc(s: ^Shared, t: ^thread.Thread) {
	if t != nil {
		sync.atomic_store(&s.running, false)
		thread.join(t)
		thread.destroy(t)
	}
	frame_free(&s.latest)
}
