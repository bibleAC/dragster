// Package link talks to the Teensy camera over USB serial, in a goroutine of
// its own, and hands finished frames to the UI over a channel (the Go
// version of host/common/serial.c and view.c's serial thread).
//
// Protocol:
//
//	PC -> Teensy:  'c'
//	Teensy -> PC:  "FRM1" | width u16 LE | height u16 LE | length u32 LE | pixels
//
// Anything before "FRM1" is the Teensy's own text output and is skipped.
//
// The UI goroutine owns all viewer state, so the link never touches it: it
// only sends frames on Frames() and calls the wake function (the window's
// Invalidate) so the UI picks them up in its next frame.
package link

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"sync"
	"sync/atomic"
	"time"

	"go.bug.st/serial"
)

const (
	timeout  = time.Second // per read, like the C viewer
	maxDim   = 4096
	maxSkip  = 1 << 20 // give up after 1 MiB without "FRM1"
	queueLen = 4       // frames waiting for the UI; older ones are dropped beyond this
)

var magic = []byte("FRM1")

// Frame is one camera frame: W*H bytes of Y (grey), row by row, top to bottom.
type Frame struct {
	W, H int
	Px   []byte
	At   time.Time // when it finished arriving
}

// Link is a running connection (or attempts at one) to a serial port.
type Link struct {
	port   string
	wake   func()
	frames chan Frame
	status atomic.Pointer[string]
	stop   chan struct{}
	done   chan struct{}
	once   sync.Once
}

// Start opens port in the background, retrying until the Teensy is there,
// and keeps asking it for frames until Close. wake is called after every
// frame and status change (pass the window's Invalidate).
func Start(port string, wake func()) *Link {
	l := &Link{port: port, wake: wake, frames: make(chan Frame, queueLen),
		stop: make(chan struct{}), done: make(chan struct{})}
	l.setStatus("starting")
	go l.run()
	return l
}

// Frames delivers the frames, oldest first. Drain it at the start of each UI frame.
func (l *Link) Frames() <-chan Frame { return l.frames }

// Status is a one-line description of the connection; it starts with
// "streaming" while frames are coming in.
func (l *Link) Status() string { return *l.status.Load() }

// Close stops the goroutine and closes the port.
func (l *Link) Close() {
	l.once.Do(func() { close(l.stop) })
	<-l.done
}

func (l *Link) setStatus(s string) {
	if old := l.status.Load(); old != nil && *old == s {
		return
	}
	l.status.Store(&s)
	if l.wake != nil {
		l.wake()
	}
}

func (l *Link) stopped() bool {
	select {
	case <-l.stop:
		return true
	default:
		return false
	}
}

// sleep waits d, or less if Close is called; false if it was.
func (l *Link) sleep(d time.Duration) bool {
	select {
	case <-l.stop:
		return false
	case <-time.After(d):
		return true
	}
}

func (l *Link) run() {
	defer close(l.done)
	for !l.stopped() {
		p, err := open(l.port)
		if err != nil {
			l.setStatus(fmt.Sprintf("waiting for %s ...", l.port))
			if !l.sleep(500 * time.Millisecond) {
				return
			}
			continue
		}
		l.setStatus("connected")

		// Close the port when asked to stop, which also ends a blocked read.
		closed := make(chan struct{})
		go func() {
			select {
			case <-l.stop:
			case <-closed:
			}
			p.Close()
		}()

		r := bufio.NewReaderSize(timeoutReader{p}, 64*1024)
		for !l.stopped() {
			f, err := getFrame(p, r)
			if err != nil {
				if !l.stopped() {
					l.setStatus(err.Error())
				}
				break // reopen: also flushes half-read frames
			}
			l.send(f)
			l.setStatus("streaming from " + l.port)
		}
		close(closed)
		if !l.sleep(200 * time.Millisecond) {
			return
		}
	}
}

// send queues a frame for the UI, dropping the oldest if the UI is behind
// (e.g. while the window is hidden), so the link never blocks.
func (l *Link) send(f Frame) {
	for {
		select {
		case l.frames <- f:
			if l.wake != nil {
				l.wake()
			}
			return
		default:
			select {
			case <-l.frames:
			default:
			}
		}
	}
}

func open(port string) (serial.Port, error) {
	p, err := serial.Open(port, &serial.Mode{BaudRate: 115200}) // raw mode; USB serial ignores the baud rate
	if err != nil {
		return nil, err
	}
	if err := p.SetReadTimeout(timeout); err != nil {
		p.Close()
		return nil, err
	}
	p.ResetInputBuffer()
	return p, nil
}

var errTimeout = errors.New("timeout")

// timeoutReader turns go.bug.st/serial's "0 bytes, no error" on a read
// timeout into an error, so io.ReadFull and bufio don't spin.
type timeoutReader struct{ p serial.Port }

func (t timeoutReader) Read(b []byte) (int, error) {
	n, err := t.p.Read(b)
	if n == 0 && err == nil {
		return 0, errTimeout
	}
	return n, err
}

// getFrame asks for one frame and reads it.
func getFrame(w io.Writer, r *bufio.Reader) (Frame, error) {
	if _, err := w.Write([]byte{'c'}); err != nil {
		return Frame{}, errors.New("write failed (Teensy disconnected?)")
	}
	if err := findMagic(r); err != nil {
		return Frame{}, errors.New(`no frame received (no "FRM1" from the Teensy)`)
	}
	var hdr [8]byte
	if _, err := io.ReadFull(r, hdr[:]); err != nil {
		return Frame{}, errors.New("frame header incomplete")
	}
	fw := int(binary.LittleEndian.Uint16(hdr[0:]))
	fh := int(binary.LittleEndian.Uint16(hdr[2:]))
	n := int(binary.LittleEndian.Uint32(hdr[4:]))
	if fw == 0 || fh == 0 || fw > maxDim || fh > maxDim || n != fw*fh {
		return Frame{}, errors.New("bad frame header")
	}
	px := make([]byte, n) // a new buffer per frame: the UI may still hold the previous one
	if _, err := io.ReadFull(r, px); err != nil {
		return Frame{}, errors.New("frame data incomplete")
	}
	return Frame{W: fw, H: fh, Px: px, At: time.Now()}, nil
}

// findMagic skips bytes until "FRM1" has been read.
func findMagic(r *bufio.Reader) error {
	var win [4]byte
	for skipped := 0; skipped < maxSkip; skipped++ {
		c, err := r.ReadByte()
		if err != nil {
			return err
		}
		copy(win[:], win[1:])
		win[3] = c
		if skipped >= 3 && bytes.Equal(win[:], magic) {
			return nil
		}
	}
	return errors.New("no magic")
}
