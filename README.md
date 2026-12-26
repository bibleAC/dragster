# Dragster

A line follower for straight tracks: a Teensy 4.1 with an OV7725 camera. This repo has the firmware, the PC tools, the bench board and the mechanical parts.

Run everything from this folder. `just` on its own lists the recipes.

## Folders

| Folder | What it holds |
|---|---|
| `firmware/` | Teensy firmware: PlatformIO, FreeRTOS, camera capture, SD run logger |
| `lib/` | C code shared by the firmware and the PC tools: `linedet` (line detection), `runlog` (log format), `packet` and `ota` (wireless update), `pgm` (images) |
| `host/` | PC tools: the viewers, the line detection bench and the generators |
| `params/` | Saved settings for each algorithm and for the camera |
| `images/real/` | Camera frames used by the line detection bench |
| `hardware/dragster_bench/` | KiCad project for the camera bench board |
| `mechanics/` | OpenSCAD parts: `ov7725_holder/` (bench test camera holder), `chassis/` (the car) |
| `calc/` | Calculation sheets, such as the drivetrain |
| `docs/` | Reference manuals |
| `scripts/` | Viewer benchmarks |

## Viewers

**`host/zview` (Zig + raylib) is the main viewer. New features go there.**

| Viewer | Written in | Run with | Role |
|---|---|---|---|
| `host/zview` | Zig + raylib | `just zview` | Main |
| `host/view` | C + SDL3 | `just view` | Reference |
| `host/gview` | Go + Gio | `just gview` | Earlier port |
| `host/oview` | Odin + SDL3 | `just oview` | Learning port |

With no arguments a viewer shows the live camera over USB. Give it a log to play a run back: `just zview runs/fake.log`.

## Common commands

| Command | What it does |
|---|---|
| `just fake` | Make a fake run log, to try the viewers without the robot |
| `just gen` | Generate the synthetic frames in `images/synthetic/` |
| `just bench` | Run every algorithm on the images; results go to `out/` |
| `just fw-upload` | Build the firmware and flash the Teensy |
| `just fw-test` | Run the firmware unit tests on the PC |
| `just fw-compiledb` | Regenerate `firmware/compile_commands.json` for clangd |
| `./scripts/bench_all.sh [seconds] [log]` | Build all four viewers and compare their speed; results go to `bench/` |
| `./scripts/bench.sh <seconds> <viewer> <log>` | Measure one viewer that is already built |

## Not in git

Generated files are ignored: `build/`, `out/`, `runs/`, `bench/`, `exports/`, `images/synthetic/`, and the caches of Zig, clangd and KiCad. Run logs in `runs/` are ignored too, so back up any real run you want to keep.

`tree --gitignore` prints the tree without them.
