package link

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"os"
	"strconv"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

func frameBytes(text string, w, h int, v byte) []byte {
	var b bytes.Buffer
	b.WriteString(text + "FRM1")
	binary.Write(&b, binary.LittleEndian, uint16(w))
	binary.Write(&b, binary.LittleEndian, uint16(h))
	binary.Write(&b, binary.LittleEndian, uint32(w*h))
	b.Write(bytes.Repeat([]byte{v}, w*h))
	return b.Bytes()
}

func TestGetFrame(t *testing.T) {
	in := append(frameBytes("boot ok\nFRM", 4, 2, 7), frameBytes("", 3, 3, 9)...)
	r := bufio.NewReader(bytes.NewReader(in))
	var out bytes.Buffer
	f, err := getFrame(&out, r)
	if err != nil || f.W != 4 || f.H != 2 || len(f.Px) != 8 || f.Px[7] != 7 {
		t.Fatalf("frame 1: %+v %v", f, err)
	}
	f, err = getFrame(&out, r)
	if err != nil || f.W != 3 || f.Px[8] != 9 || out.String() != "cc" {
		t.Fatalf("frame 2: %+v %v, sent %q", f, err, out.String())
	}
	if _, err := getFrame(&out, r); err == nil {
		t.Fatal("read a frame from nothing")
	}
}

// openPTY makes a pseudo terminal: the master end plays the Teensy, the
// slave path is the "serial port" the link opens.
func openPTY(t *testing.T) (*os.File, string) {
	m, err := os.OpenFile("/dev/ptmx", os.O_RDWR|unix.O_NOCTTY, 0)
	if err != nil {
		t.Skip("no ptmx:", err)
	}
	if err := unix.IoctlSetPointerInt(int(m.Fd()), unix.TIOCSPTLCK, 0); err != nil {
		t.Fatal(err)
	}
	n, err := unix.IoctlGetInt(int(m.Fd()), unix.TIOCGPTN)
	if err != nil {
		t.Fatal(err)
	}
	return m, "/dev/pts/" + strconv.Itoa(n)
}

// The whole link against a fake Teensy on a pseudo terminal.
func TestLinkPTY(t *testing.T) {
	m, port := openPTY(t)
	defer m.Close()
	go func() { // fake Teensy: answer every 'c' with a frame
		b := make([]byte, 1)
		for v := byte(1); ; v++ {
			if _, err := m.Read(b); err != nil {
				return
			}
			if b[0] == 'c' {
				m.Write(frameBytes("dbg\n", 32, 24, v))
			}
		}
	}()
	woke := make(chan struct{}, 100)
	l := Start(port, func() {
		select {
		case woke <- struct{}{}:
		default:
		}
	})
	defer l.Close()
	deadline := time.After(5 * time.Second)
	got := 0
	for got < 3 {
		select {
		case f := <-l.Frames():
			if f.W != 32 || f.H != 24 || len(f.Px) != 32*24 {
				t.Fatalf("frame %+v", f)
			}
			got++
		case <-deadline:
			t.Fatalf("only %d frames; status %q", got, l.Status())
		}
	}
	if s := l.Status(); s != "streaming from "+port {
		t.Fatalf("status %q", s)
	}
}

// Without a port the link keeps waiting and says so, and Close still returns.
func TestLinkNoPort(t *testing.T) {
	l := Start("/dev/nonexistent-tty", nil)
	time.Sleep(100 * time.Millisecond)
	if s := l.Status(); s != "waiting for /dev/nonexistent-tty ..." {
		t.Fatalf("status %q", s)
	}
	l.Close()
}
