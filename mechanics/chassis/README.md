# Dragster chassis

Open `layout.scad` in OpenSCAD. All settings are in the Customizer. Pick a `print_` entry in `part` to get one printable piece.
`stl/` holds those pieces exported with the default settings.

## Prints
| Part | Orientation | Notes |
|---|---|---|
| print_base | upside down, top face on the bed | base and suction skirt in one piece; pockets bridge over the floor |
| print_pod | plate on the bed | bearing towers, motor plate, battery cradle |
| print_front | beam on the bed | beam, camera piece and its cheeks |
| print_servo_tower | foot on the bed | |
| print_knuckles | lower ear on the bed | two knuckles; the left one has the drag-link arm |
| print_fan_mount | flat | |
| print_pcb_spacers | flat | 4 spacers |
| test_wheel/stl | hub outer face down, mould parts flat side down | 2 rear hubs, 2 front hubs, front_spacers x2 sets, moulds, sled |

## Hardware
| Qty | Item | Where |
|---|---|---|
| 20 | M3 heat-set insert, 4 mm long, 4.0 mm hole | base bosses |
| 16 | M3 x 6 socket head | pod 5, beam 5, servo tower 3, fan mount 3 |
| 4 | M3 x 12 socket head | PCB, through PCB and spacer |
| 2 | M3 x 20 + M3 nyloc | kingpins |
| 2 | M3 x 12 + washer (printed in front_spacers) | front wheel axles, into an insert in each knuckle stub (2 more inserts) |
| 4 | M3 x 10 self-tapping (or M3 into the 2.5 mm pilot) | servo tabs to the tower legs |
| 2 | M3 x 4 grub screw + M3 nut | rear hubs on the D-flat axle |
| 2 | 684ZZ (4 x 9 x 4) | rear towers |
| 4 | 683ZZ (3 x 7 x 3) | front hubs |
| 1 | 4 mm D-flat rod, about 112 mm | rear axle |
| 4 | M2 ball link (2 mm pin) | tie rod and drag link ends |

## Guesses to measure
Servo tab height from the output face (servo_tab_height), motor screw spacing and hole (motor_hole_spacing, motor_screw_hole),
fan length (fan_length), fan ESC size, battery size, and the PCB (not designed yet).

## Collision check
`python3 collide.py layout.scad /tmp/stl` (needs openscad and pip: trimesh manifold3d python-fcl networkx scipy).
It prints overlaps and gaps under 1 mm; "joint/mating pair" lines are parts that are meant to touch.
