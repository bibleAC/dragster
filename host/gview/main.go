// gview: the dragster's camera viewer, in Gio. Live from the Teensy over USB,
// or playing back a run log from the SD card (lib/runlog/runlog.h).
//
// Usage: gview                         live from /dev/ttyACM0
//
//	gview /dev/ttyACM1            live from another port
//	gview runs/run_7.log          play back a log; runs/run_7.csv is
//	                              loaded with it if it exists
//	gview runs/run_7.log m.csv    ... with this metrics CSV
//	gview runs/run_7.csv          only the metrics, no frames
//
// Both modes show the frame with the detected line, a timeline, plots of the
// detection and the logged channels and metrics over time, and the detection
// algorithms with a slider panel for their parameters:
//
//	live  the last liveFrames frames are kept in memory with the PC's
//	      detection and the sharpness (focus), so you can pause, scrub back
//	      and save them as a log (W).
//	log   what the robot detected is drawn in orange; the selected PC
//	      algorithm runs on the same frame in teal. If it is the robot's
//	      algorithm it starts from the parameters stored in the log and should
//	      say "same"; a difference means the firmware and PC builds disagree.
//
// Keys:  Space          live: pause / resume     log: play / pause
//
//	     [ / ] or , / .  playback speed ([ ] are read as typed text, so
//	                    AltGr+8 / AltGr+9 on a Portuguese layout work)
//	     Left / Right   previous / next frame (Shift: 10)   Home / End
//	     A / Shift+A    next / previous algorithm (last: all of them)
//	     D              detection on / off
//	     T              tuning panel on / off   F  focus meter on / off
//	     R              reset the best sharpness (focus meter)
//	     Z              plots back to the whole buffer / run
//	     S              save the frame as a PGM (images/real/ if it exists)
//	     W              save the frames in the plot window as a log in runs/
//	     P              save the algorithm's knobs to params/<algo>.txt, print C
//	     Q / Esc        quit
//	Tuning: Up / Down select a knob, - / + change it (Shift: 10x),
//	        Backspace reset it, X reset all.
//	Mouse:  click or drag on the timeline or a plot to jump there; wheel over
//	        a plot zooms around the mouse, over the plot names it scrolls them;
//	        algorithm dropdown; drag a slider, wheel over it, right click resets.
//
// The code is split by what it draws: main.go (setup, state, the frame loop),
// input.go (keys and mouse), frame.go (camera frame + overlay), timeline.go
// (timeline and playback), plots.go, sidebar.go, tuning.go (sliders and the
// algorithm dropdown), live.go (frames from the USB link), save.go (S, W, P).
package main

import (
	"fmt"
	"image/color"
	"log"
	"math"
	"os"
	"path/filepath"
	"strings"
	"time"

	"gioui.org/app"
	"gioui.org/layout"
	"gioui.org/op"
	"gioui.org/op/paint"
	"gioui.org/unit"
	"gioui.org/widget/material"

	"dragster/gview/cdet"
	"dragster/gview/link"
	"dragster/gview/source"
	"dragster/gview/theme"
	"dragster/gview/tune"
)

const (
	liveFrames = 1440   // ~10 s at 144 fps, ~110 MB at 320x240
	liveSpanMs = 5000.0 // plot window while following live
	noSeq      = math.MaxUint32
)

// Playback speeds; [ ] or , . step through them.
var speeds = []float32{0.05, 0.1, 0.25, 0.5, 1, 2, 4}

func main() {
	arg := "/dev/ttyACM0"
	if len(os.Args) > 1 {
		arg = os.Args[1]
	}
	live := !isRegular(arg)
	csvOnly := !live && strings.EqualFold(filepath.Ext(arg), ".csv")

	var src *source.Source
	var err error
	switch {
	case live:
		src = source.NewLive(liveFrames, []string{"sharpness"})
	case csvOnly:
		src, err = source.OpenCSV(arg)
	default:
		src, err = source.OpenLog(arg)
	}
	if err != nil {
		log.Fatal(err)
	}
	for _, w := range src.Warn {
		log.Printf("%s: %s", src.Path, w)
	}

	// The metrics CSV: given, or next to the log with the same name.
	if !live && !csvOnly {
		csvPath := strings.TrimSuffix(arg, filepath.Ext(arg)) + ".csv"
		if len(os.Args) > 2 {
			csvPath = os.Args[2]
		}
		if isRegular(csvPath) {
			if msg, err := src.AttachCSV(csvPath); err != nil {
				log.Print(err)
			} else {
				fmt.Println(msg)
			}
		} else if len(os.Args) > 2 {
			log.Printf("%s: not found", csvPath)
		}
	}

	tn, msgs := tune.Load()
	for _, m := range msgs {
		fmt.Println(m)
	}
	if len(tn.Algos) == 0 {
		log.Fatal("no algorithms in line_algos[]")
	}

	// Gio needs the main goroutine for the window system (app.Main), so the
	// viewer runs in its own goroutine.
	go func() {
		w := new(app.Window)
		w.Option(app.Title("dragster view - "+arg), app.Size(unit.Dp(1280), unit.Dp(860)))
		if err := run(w, src, tn, arg); err != nil {
			log.Fatal(err)
		}
		os.Exit(0)
	}()
	app.Main()
}

func isRegular(path string) bool {
	st, err := os.Stat(path)
	return err == nil && st.Mode().IsRegular()
}

// detection is one algorithm's result on the shown frame.
type detection struct {
	res cdet.Result
	us  float64 // how long it took
}

func detect(px []byte, w, h int, a cdet.Algo, p *cdet.Params) detection {
	t0 := time.Now()
	r := cdet.Detect(px, w, h, a, p)
	return detection{res: r, us: float64(time.Since(t0).Nanoseconds()) / 1000}
}

// viewer is everything the UI remembers between frames. Only the UI
// goroutine touches it; the USB link talks to it through a channel.
type viewer struct {
	th      *material.Theme
	win     *app.Window
	src     *source.Source
	tune    *tune.Tune
	link    *link.Link // live only
	live    bool
	csvOnly bool
	now     time.Time // this frame's time (gtx.Now)

	// Position and playback. The position is kept as a record seq, which
	// stays put while live frames come and go.
	curSeq   uint32
	idx      int  // index of curSeq this frame
	newIdx   int  // where input wants to go this frame
	jumped   bool // stepped or scrubbed: stops playback / freezes live
	paused   bool // live: frozen buffer; log: not playing
	playT    float32
	speed    int // index into speeds
	lastTick time.Time

	// Plot window (ms) and which plots are on screen.
	view0, view1 float32
	viewSet      bool
	plotFirst    int
	series       []series
	plotCache    []plotImage // plots.go

	// The shown frame.
	shownSeq uint32
	px       []byte        // its pixels (a copy), nil if it has none
	img      paint.ImageOp // the same, ready for the GPU
	sharp    float32       // its sharpness
	best     float32       // best sharpness seen (focus meter)

	// Detection.
	detectOn    bool
	showTuning  bool
	showFocus   bool
	algo        int // index into tune.Algos; len(tune.Algos) = all of them
	robotAlgo   int // log: the robot's algorithm, -1 if not in this build
	robotParams cdet.Params
	det         []detection
	detDirty    bool

	// Live statistics.
	status        string
	fps           float32
	framesThisSec int
	fpsT0         time.Time
	start         time.Time // t_us of live records counts from here
	lastUs        uint32

	// Widgets that remember things between frames (tuning.go, timeline.go, plots.go).
	knobs tuneState
	menu  menuState
	tags  tags

	timelineX, timelineW   float32 // where the timeline was drawn, for the mouse
	plotsX, plotsW, plotsH float32 // the same for the plots

	flash      string // short message after S, W, P
	flashUntil time.Time
	quit       bool
}

// tags are the event targets: Gio routes pointer and keyboard events to
// the address of something the viewer owns. Any comparable value works;
// pointers to fields of one struct are handy.
type tags struct {
	text, timeline, plots, labels, menuBox, menuList, menuOutside int
	knobRow                                                       [64]int
}

func run(w *app.Window, src *source.Source, tn *tune.Tune, arg string) error {
	th, err := theme.Load()
	if err != nil {
		return err
	}
	v := &viewer{
		th: th, win: w, src: src, tune: tn,
		live: src.Live, csvOnly: src.CSVOnly,
		paused: !src.Live, speed: 4, shownSeq: noSeq,
		detectOn: true, showTuning: true, showFocus: src.Live,
		robotAlgo: -1, robotParams: cdet.DefaultParams(), detDirty: true,
		start: time.Now(), fpsT0: time.Now(),
	}
	v.view1 = 1
	if v.live {
		v.view1, v.viewSet = liveSpanMs, true
	}
	v.knobs.drag = -1

	// Log: the robot's algorithm and parameters; the PC starts from them.
	if !v.live && !v.csvOnly {
		for a, al := range tn.Algos {
			if al.Name == src.Hdr.Algo {
				v.robotAlgo = a
			}
		}
		if src.Hdr.ParamsMatch {
			v.robotParams = src.Hdr.Params
			if v.robotAlgo >= 0 {
				*tn.Params(v.robotAlgo) = src.Hdr.Params
			}
		}
	}
	v.algo = max(v.robotAlgo, 0)
	v.series = makeSeries(src)

	if v.live {
		v.link = link.Start(arg, w.Invalidate) // Invalidate asks for a new frame: safe from any goroutine
		defer v.link.Close()
	}

	stopProfile := startProfile() // debug.go
	defer stopProfile()
	stats := newFrameStats()

	var ops op.Ops
	for {
		switch e := w.Event().(type) {
		case app.DestroyEvent:
			return e.Err
		case app.FrameEvent:
			t0 := time.Now()
			gtx := app.NewContext(&ops, e)
			v.frame(gtx)
			t1 := time.Now()
			e.Frame(gtx.Ops)
			stats.add(t1.Sub(t0), time.Since(t1))
			if v.quit {
				return nil
			}
		}
	}
}

// single reports whether one algorithm is selected (not "all").
func (v *viewer) single() bool { return v.algo < len(v.tune.Algos) }

// params is the selected algorithm's parameter set (nil for "all").
func (v *viewer) params() *cdet.Params {
	if !v.single() {
		return nil
	}
	return v.tune.Params(v.algo)
}

// frame is one turn of the loop: input first, so this frame already shows
// its effect, then the state that follows from it, then drawing.
func (v *viewer) frame(gtx layout.Context) {
	v.now = gtx.Now
	v.idx = v.src.FindSeq(v.curSeq)
	v.newIdx = v.idx
	v.jumped = false

	v.syncKnobs() // tuning.go
	v.input(gtx)  // input.go
	if v.live {
		v.takeFrames() // live.go
	}
	v.position() // timeline.go
	v.updateShown()

	v.layout(gtx)

	// Ask for the next frame while something moves on its own. Live frames
	// ask for themselves (the link calls Invalidate).
	if !v.live && !v.paused {
		gtx.Execute(op.InvalidateCmd{})
	}
	if !v.flashUntil.IsZero() {
		if v.now.After(v.flashUntil) {
			v.flash, v.flashUntil = "", time.Time{}
		} else {
			gtx.Execute(op.InvalidateCmd{At: v.flashUntil})
		}
	}
}

// updateShown loads the current record's frame when it changed, and reruns
// the detection when the frame, algorithm or parameters changed.
func (v *viewer) updateShown() {
	n := v.src.Count()
	if n > 0 && v.curSeq != v.shownSeq {
		px, err := v.src.Pixels(v.idx)
		if err != nil {
			log.Print(err)
		}
		v.px = nil
		if px != nil {
			v.px = append([]byte(nil), px...) // the source reuses its buffer
			v.img = frameImage(v.px, v.src.Hdr.Width, v.src.Hdr.Height)
			v.sharp = source.Sharpness(v.px, v.src.Hdr.Width, v.src.Hdr.Height)
			v.best = max(v.best, v.sharp)
		}
		v.shownSeq = v.curSeq
		v.detDirty = true
	}
	if v.detDirty {
		v.det = make([]detection, len(v.tune.Algos))
		if v.detectOn && v.px != nil {
			w, h := v.src.Size()
			for a, al := range v.tune.Algos {
				if !v.single() || a == v.algo {
					v.det[a] = detect(v.px, w, h, al, v.tune.Params(a))
				}
			}
		}
		v.detDirty = false
	}
}

// say shows a short message in the top bar for a few seconds, and prints it.
func (v *viewer) say(format string, args ...any) {
	v.flash = fmt.Sprintf(format, args...)
	v.flashUntil = v.now.Add(3 * time.Second)
	fmt.Println(v.flash)
}

// layout draws the window: the frame, timeline and plots on the left, the
// sidebar on the right. layout.Flex shares the width out: Rigid children
// take what they need (the sidebar's fixed width), Flexed ones the rest.
func (v *viewer) layout(gtx layout.Context) layout.Dimensions {
	paint.Fill(gtx.Ops, theme.Desk)
	v.textInputArea(gtx) // input.go
	return layout.Flex{}.Layout(gtx,
		layout.Flexed(1, v.mainArea),
		layout.Rigid(v.sidebar), // sidebar.go
	)
}

// mainArea stacks the frame (about half the height), the timeline and the
// plots. Flexed weights share the height left after the Rigid timeline.
func (v *viewer) mainArea(gtx layout.Context) layout.Dimensions {
	if v.csvOnly { // no frames: all plots
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
			layout.Rigid(v.timelineRow),
			layout.Flexed(1, v.plotsView),
		)
	}
	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Flexed(0.52, v.frameView), // frame.go
		layout.Rigid(v.timelineRow),      // timeline.go
		layout.Flexed(0.48, v.plotsView), // plots.go
	)
}

// dp converts a size in dp (device independent pixels: what the C viewer's
// pixel constants become) to pixels on this screen. Gio measures in dp so the
// window looks the same on a high-DPI screen; drawing happens in pixels.
func dp(gtx layout.Context, v float32) float32 { return v * gtx.Metric.PxPerDp }

// lineH is the height of one line of text, in pixels.
func lineH(gtx layout.Context) float32 { return float32(gtx.Sp(15)) * 1.35 }

// colorT is the colour type the theme uses.
type colorT = color.NRGBA

type knobT = cdet.Knob

var defaultParams = cdet.DefaultParams()
