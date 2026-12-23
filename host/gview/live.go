package main

import (
	"time"

	"dragster/gview/cdet"
	"dragster/gview/source"
)

// takeFrames takes in the frames the USB link has received since the last
// UI frame (milestone 8). The link runs in its own goroutine and only hands
// frames over through a channel, so all the viewer's state stays in this
// goroutine and needs no locks. Each frame is recorded as the robot would
// record it: PC detection, timing and sharpness, so the buffer can be
// scrubbed, plotted and saved as a run log.
func (v *viewer) takeFrames() {
	for {
		select {
		case f := <-v.link.Frames():
			v.takeFrame(f.Px, f.W, f.H, f.At)
			continue
		default:
		}
		break
	}
	v.status = v.link.Status()

	// Frames per second, over the last second.
	if el := v.now.Sub(v.fpsT0); el >= time.Second {
		v.fps = float32(float64(v.framesThisSec) / el.Seconds())
		v.framesThisSec, v.fpsT0 = 0, v.now
	} else if v.fps > 0 || v.framesThisSec > 0 {
		v.win.Invalidate() // come back to update the fps even if frames stop
	}
}

func (v *viewer) takeFrame(px []byte, w, h int, at time.Time) {
	v.framesThisSec++
	nowUs := uint32(at.Sub(v.start).Microseconds())
	defer func() { v.lastUs = nowUs }()
	if v.paused {
		return // frozen: look at the buffer while frames keep coming
	}
	rec := cdet.Record{TUs: nowUs, FrameNo: v.src.NextSeq()}
	if v.lastUs != 0 {
		rec.LoopUs = nowUs - v.lastUs
	}
	if v.detectOn && v.single() {
		d := detect(px, w, h, v.tune.Algos[v.algo], v.params())
		rec.Det, rec.DetectUs = d.res, uint32(d.us)
	}
	rec.Channels = []float32{source.Sharpness(px, w, h)}
	v.src.Push(px, w, h, rec)
	v.newIdx = v.src.Count() - 1
}
