#!/bin/bash
# Run from dragster/:  ./scripts/bench_all.sh [seconds] [log]
# Builds the four viewers optimised, then runs each one: press Space in the
# viewer to start playback, then Enter in the terminal. Results go to bench/.
set -e
secs=${1:-15}
log=${2:-runs/long.log}
mkdir -p build bench

echo "== building"
clang -std=c2y -fdefer-ts -O2 -Wno-gnu-designator -Ilib/linedet -Ilib/pgm -Ilib/runlog -Ihost/common -Ihost/view \
    host/view/view.c host/view/source.c host/view/csv.c host/view/runs.c host/view/camctl.c \
    host/common/serial.c host/common/bmp.c host/common/ui.c host/common/tune.c \
    lib/linedet/linedet.c lib/pgm/pgm.c -o build/view-fast -lm $(pkg-config --cflags --libs sdl3 sdl3-ttf)
clang -std=c2y -O2 -c lib/linedet/linedet.c -Ilib/linedet -o build/linedet.o
ar rcs build/liblinedet.a build/linedet.o
odin build host/oview -o:speed -out:build/oview-fast
(cd host/gview && go build -o ../../build/gview-fast .)
(cd host/zview && zig build -Doptimize=ReleaseSafe -Ddisplay=wayland)
set +e

run() {
    name=$1; shift
    echo
    echo "== $name"
    VIEW_STATS=1 GVIEW_STATS=1 "$@" "$log" > bench/$name.txt 2>&1 &
    pid=$!
    read -p "Press Space in the $name window, keep the mouse still, then press Enter here "
    t0=$(awk '{print $14+$15}' /proc/$pid/stat)
    sleep "$secs"
    t1=$(awk '{print $14+$15}' /proc/$pid/stat)
    kill $pid 2>/dev/null
    wait $pid 2>/dev/null
    cpu=$(( (t1 - t0) * 100 / ($(getconf CLK_TCK) * secs) ))
    echo "cpu: $cpu% of one core" >> bench/$name.txt
    grep -E "fps|cpu:" bench/$name.txt | tail -4
}

run c    ./build/view-fast
run odin ./build/oview-fast
run gio  ./build/gview-fast
run zig  ./host/zview/zig-out/bin/zview

echo
echo "Paste the lines above (or the files in bench/) into the thread."
