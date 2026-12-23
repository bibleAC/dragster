package main

import (
	"fmt"
	"os"
	"runtime/pprof"
	"time"
)

// Performance switches, read from the environment:
//
//	GVIEW_CPUPROF=cpu.prof  write a CPU profile until the window closes
//	                        (read it with: go tool pprof -top -cum build/gview cpu.prof)
//	GVIEW_STATS=1           print frame times every 2 s
func startProfile() (stop func()) {
	path := os.Getenv("GVIEW_CPUPROF")
	if path == "" {
		return func() {}
	}
	f, err := os.Create(path)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return func() {}
	}
	if err := pprof.StartCPUProfile(f); err != nil {
		fmt.Fprintln(os.Stderr, err)
		f.Close()
		return func() {}
	}
	fmt.Println("profiling to", path)
	return func() {
		pprof.StopCPUProfile()
		f.Close()
		fmt.Println("wrote", path)
	}
}

// frameStats measures how long each frame takes: building it (our code)
// and handing it to the GPU (Gio's renderer).
type frameStats struct {
	on               bool
	t0               time.Time
	n                int
	build, gpu       time.Duration
	maxBuild, maxGPU time.Duration
}

func newFrameStats() *frameStats {
	return &frameStats{on: os.Getenv("GVIEW_STATS") != "", t0: time.Now()}
}

func (s *frameStats) add(build, gpu time.Duration) {
	if !s.on {
		return
	}
	s.n++
	s.build += build
	s.gpu += gpu
	s.maxBuild = max(s.maxBuild, build)
	s.maxGPU = max(s.maxGPU, gpu)
	if el := time.Since(s.t0); el >= 2*time.Second {
		ms := func(d time.Duration) float64 { return float64(d.Microseconds()) / 1000 }
		fmt.Printf("%5.1f fps  build avg %5.2f max %5.2f ms  gpu avg %5.2f max %5.2f ms\n",
			float64(s.n)/el.Seconds(), ms(s.build)/float64(s.n), ms(s.maxBuild),
			ms(s.gpu)/float64(s.n), ms(s.maxGPU))
		*s = frameStats{on: true, t0: time.Now()}
	}
}
