# Dragster line follower: firmware (PlatformIO) + PC tools, all from here.
#   just            list the recipes
#   just view       viewer, live from the Teensy over USB
#   just view f.log same viewer, playing back a run log from the SD card (O: pick another, B: compare)
#   just gen bench  synthetic frames + algorithm bench
#   just fw-upload  build and flash the Teensy

cc     := "clang"
warn   := "-std=c2y -fdefer-ts -Wall -Wextra -Wpedantic -Wno-gnu-designator"
inc    := "-Ilib/linedet -Ilib/pgm -Ilib/runlog -Ihost/common"
# Bench and generator: optimised, with conversion warnings (this code goes to the Teensy).
opt    := warn + " -O2 -Wconversion " + inc
# Interactive tools: debug build with AddressSanitizer + UBSan.
dbg    := warn + " -O0 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined " + inc

detect := "lib/linedet/linedet.c"
pgm    := "lib/pgm/pgm.c"
common := "host/common/serial.c host/common/bmp.c"
ui     := "host/common/ui.c host/common/tune.c"
sdl    := "`pkg-config --cflags --libs sdl3 sdl3-ttf`"

default:
    @just --list

# ---------- PC tools ----------

build-gen:
    mkdir -p build
    {{cc}} {{opt}} host/gen/gen.c {{pgm}} -o build/gen -lm

build-bench:
    mkdir -p build
    {{cc}} {{opt}} host/bench/bench.c {{pgm}} {{detect}} -o build/bench -lm

build-grab:
    mkdir -p build
    {{cc}} {{dbg}} host/frame_grab/grab.c {{common}} -o build/frame_grab

build-view:
    mkdir -p build
    {{cc}} {{dbg}} -Ihost/view host/view/view.c host/view/source.c host/view/csv.c host/view/runs.c host/view/camctl.c {{common}} {{ui}} {{detect}} {{pgm}} -o build/view -lm {{sdl}}

build-view-fast:
    mkdir -p build
    {{cc}} {{warn}} -O2 {{inc}} -Ihost/view host/view/view.c host/view/source.c host/view/csv.c host/view/runs.c host/view/camctl.c {{common}} {{ui}} {{detect}} {{pgm}} -o build/view-fast -lm {{sdl}}

build-fake:
    mkdir -p build
    {{cc}} {{opt}} host/run_fake/run_fake.c {{detect}} -o build/run_fake -lm

build: build-gen build-bench build-grab build-view build-fake

oview *args: build-oview
    ./build/oview {{args}}

build-linedet:
    mkdir -p build
    {{cc}} -std=c2y -O2 -c {{detect}} -o build/linedet.o
    ar rcs build/liblinedet.a build/linedet.o

build-oview: build-linedet
    odin build host/oview -out:build/oview -o:speed -debug -vet -strict-style

build-zview:
    cd host/zview && zig build -Doptimize=ReleaseSafe -Ddisplay=wayland

zview *args: build-zview
    ./host/zview/zig-out/bin/zview {{args}}

# Write synthetic frames + ground truth into images/synthetic/.
gen: build-gen
    mkdir -p images/synthetic
    ./build/gen images/synthetic

# Run every algorithm on images/synthetic and images/real; overlays + results.csv in out/.
bench: build-bench
    mkdir -p out
    ./build/bench images out

# Same bench with AddressSanitizer + UBSan.
bench-debug:
    mkdir -p build out
    {{cc}} {{dbg}} host/bench/bench.c {{pgm}} {{detect}} -o build/bench-debug -lm
    ./build/bench-debug images out

test-io:
    mkdir -p build out
    {{cc}} {{dbg}} host/test_io/test_io.c {{pgm}} -o build/test_io
    ./build/test_io

# One frame to a BMP:  just grab [port] [file.bmp]
grab *args: build-grab
    ./build/frame_grab {{args}}

# (leak report off: the graphics drivers leak a little on their own)
# Viewer: just view (live) | just view /dev/ttyACM1 | just view runs/x.log [x.csv] | just view runs/x.csv
view *args: build-view
    ASAN_OPTIONS=detect_leaks=0 ./build/view {{args}}

# Gio viewer, same keys and modes as view:  just gview [port | f.log [m.csv] | m.csv]
build-gview:
    mkdir -p build
    cd host/gview && go build -o ../../build/gview .

gview *args: build-gview
    ./build/gview {{args}}

# Made-up run log to try the viewer without the robot:  just fake [runs/fake.log] [seconds] [seed]
fake *args: build-fake
    ./build/run_fake {{args}}

# ---------- firmware ----------

fw-build:
    pio run -d firmware

fw-upload:
    pio run -d firmware -t upload

fw-monitor:
    pio device monitor -d firmware

# Native unit tests (bmp).
fw-test:
    pio test -d firmware -e native

# Regenerate firmware/compile_commands.json for clangd (after moving or changing flags).
fw-compiledb:
    pio run -d firmware -t compiledb

clean:
    rm -rf build out

test-packet:
    mkdir -p build
    {{cc}} {{dbg}} -Ilib/packet host/test_packet/test_packet.c lib/packet/packet.c -o build/test_packet
    ./build/test_packet
    

test-ota:
    mkdir -p build
    {{cc}} {{dbg}} -Ilib/packet -Ilib/ota host/test_ota/test_ota.c lib/ota/ota.c -o build/test_ota
    ./build/test_ota
    
test-ota-tx:
    mkdir -p build
    {{cc}} {{dbg}} -Ilib/packet -Ilib/ota host/test_ota_tx/test_ota_tx.c lib/ota/ota_tx.c lib/ota/ota.c lib/packet/packet.c -o build/test_ota_tx
    ./build/test_ota_tx
    

fake-teensy *args:
    mkdir -p build
    {{cc}} {{dbg}} -Ilib/packet -Ilib/ota host/fake_teensy/fake_teensy.c lib/ota/ota.c lib/packet/packet.c -o build/fake_teensy
    ./build/fake_teensy {{args}}

test-hex:
    cd host/ota && zig build test --summary all

ota *args:
    cd host/ota && zig build -Doptimize=ReleaseSafe
    ./host/ota/zig-out/bin/ota {{args}}
    
# Run every calc sheet: failed checks and errors, then a total.
calc-check:
    #!/usr/bin/env bash
    export LC_ALL=C.UTF-8
    pass=0 bad=0
    for f in calc/*.calc; do
        out=$(calc "$f" 2>&1); rc=$?
        out=$(sed 's/\x1b\[[0-9;]*m//g' <<< "$out")
        n=$(grep -c '  ✓ ' <<< "$out")
        pass=$((pass + n))
        if [ $rc -eq 0 ]; then
            echo "ok    $f ($n checks)"
        else
            bad=$((bad + 1))
            echo "FAIL  $f"
            grep -E '  ✗ | ! .*\(column [0-9]+\)$' <<< "$out" || tail -n 3 <<< "$out"
        fi
    done
    echo "$pass checks passed, $bad sheet(s) with problems"
    [ $bad -eq 0 ]