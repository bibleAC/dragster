// Dragster chassis: the whole car, assembled from the part files in parts/.
// X forward, Y left, Z up, z = 0 is the track. All sizes in mm.
// To print: pick a "print_" entry in the `part` menu (one piece off the printer each).

/* [View] */
// what to show: the whole car, one print, or one single part (single parts are for the collision check)
part = "all"; // [all, print_base, print_pod, print_front, print_servo_tower, print_pcb_spacers, print_fan_mount, print_knuckles, base, skirt, rear_wheels, axle, spur, motor, pod, cradle, ballast, battery, beam, cam_piece, camera, knuckles, front_wheels, tie_rod, servo, servo_tower, horn, drag_link, pcb_spacers, pcb, fan, fan_mount, fan_esc]
// steering angle of the left wheel, to see the linkage move and check clearances
steer = 0;           // [-20:1:20]

/* [Wheels and axles] */
// wheelbase
wheelbase            = 150;           // [100:1:250]
// front axle position (the rear axle is a wheelbase behind it)
front_axle_x         = 70;            // [0:1:150]
// rear wheel centres across the car
rear_track           = 100;           // [60:1:160]
// front wheel centres across the car
front_track          = 112;           // [60:1:160]
// kingpin distance from the centreline
kingpin_y            = 42;            // [20:0.5:60]
// rear wheel over the cast tyre, and its width
rear_wheel_d         = 50;            // [30:1:80]
rear_wheel_w         = 12;            // [4:0.5:25]
// front wheel over the cast tyre, and its width
front_wheel_d        = 36;            // [20:1:60]
front_wheel_w        = 8;             // [4:0.5:20]
// cast polyurethane tyre thickness (Shore 20A); same value as test_wheel.scad
tyre_thickness       = 3;             // [1.5:0.5:6]
// rear hub extension on the inner side (holds the grub screw); same value as test_wheel.scad
rear_hub_extension   = 8;             // [0:0.5:12]
// rear axle diameter (D-flat rod)
rear_axle_d          = 4;             // [3:0.5:6]
// rear bearings, 684ZZ: bore, outside, width
rear_bearing         = [4, 9, 4];
// front bearings, 683ZZ, two per wheel on an M3 screw axle: bore, outside, width
front_bearing        = [3, 7, 3];
// extra room on a bearing seat (0 = press fit; check with a test print)
bearing_clearance    = 0.05;          // [0:0.01:0.3]

/* [Drivetrain] */
// spur gear position across the car
spur_y               = 21.5;          // [10:0.5:40]
// spur teeth, and the gear module (15T pinion, 5:1)
spur_teeth           = 75;            // [30:1:100]
gear_module          = 0.5;           // [0.3:0.1:1]
// pinion-spur centre distance
gear_centre_distance = 22.5;          // [10:0.1:40]
// motor raised this far above the axle line
motor_angle          = 30;            // [0:1:90]
// motor mounting screws: spacing and hole (GUESS, check on the real motor)
motor_hole_spacing   = 16;            // [10:0.5:25]
motor_screw_hole     = 2.2;           // [1.6:0.1:3.4]
// slot length on the motor screws, to set the gear mesh
mesh_slot            = 0.5;           // [0:0.1:2]

/* [Steering] */
// servo output shaft position (mid-car for the weight split)
servo_x              = -5;            // [-60:0.5:40]
servo_y              = 20;            // [0:0.5:35]
// DS3218 servo: case (along, across, height), tab hole pattern, and the tabs' distance from the output face
// (tab distance is a GUESS: measure it)
servo_case           = [40, 20, 40.5];
servo_tab_holes      = [49.5, 10];
servo_tab_height     = 10;            // [5:0.5:30]
// servo horn radius
horn_radius          = 12;            // [6:0.5:25]
// which way the servo horn points: out = short knuckle arm (fast steering), in = long arm (fine steering)
link_side            = "out";         // [out, in]
// gap between the servo and the top of the fan (sets the servo height)
servo_fan_gap        = 2;             // [0.5:0.5:10]
// Ackermann (tie-rod) arm length
steering_arm         = 15;            // [8:0.5:25]
// ball links on the tie rod and drag link: pin hole
ball_link_pin        = 2;             // [1.5:0.1:3]

/* [Camera] */
// copy these two straight from the bench holder after testing: tilt (0 = ahead, 90 = down) and pivot height
camera_tilt          = 50;            // [-10:1:90]
camera_height        = 55;            // [20:1:150]
// lens position along the car
camera_x             = 96;            // [70:1:140]

/* [Suction fan] */
// skirt: sealed area under the base, walls hanging down to the ground gap above the track.
// Rear end: this far in front of the rear axle (towers, motor and cradle are behind it); front end: before the base narrows at x 40
skirt_rear           = 0.2;           // [0:0.1:40]
skirt_front_x        = 39;            // [-20:0.5:40]
skirt_width          = 70;            // [30:1:80]
skirt_ground_gap     = 1.5;           // [0.5:0.1:5]
skirt_wall           = 1.2;           // [0.8:0.1:3]
// fan across the car (0 = centreline); it sits over the middle of the skirt
fan_y                = 0;             // [-30:0.5:30]
// fan outside diameter (shop: 30) and length (GUESS, the shop doesn't say)
fan_diameter         = 30;            // [20:0.5:70]
fan_length           = 30;            // [10:0.5:60]
// fan ESC: along, across, height (GUESS until it arrives)
fan_esc_size         = [30, 13, 8];

/* [Base] */
// base underside above the track
base_height          = 9;             // [4:0.5:20]
// base plate thickness
plate_thickness      = 4;             // [3:0.5:10]
// rim depth: the solid edge band is this deep, growing down from the plate's top
rim_depth            = 8;             // [3:0.5:12]
// solid rim round the edge
rim_width            = 5;             // [2:0.5:12]
// corner rounding of the outline
corner_radius        = 6;             // [0:0.5:15]
// lightening holes: hexagon across flats, and the wall between them
hex_size             = 12;            // [6:0.5:20]
hex_wall             = 1.6;           // [0.8:0.1:4]
// a hole cut by the rim is kept only if at least this much of it is open
hex_min_open         = 3;             // [0:0.5:10]
// floor left under the hex pockets inside the skirt (keeps the suction area sealed)
pocket_floor         = 0.8;           // [0.4:0.2:3]

/* [Mounting] */
// every part screws down with M3 into a heat-set insert in a solid boss of the base
boss_diameter        = 10;            // [6:0.5:16]
// hole and length of the M3 heat-set insert (check the insert's data sheet)
insert_hole          = 4.0;           // [3:0.05:5]
insert_length        = 4;             // [3:0.1:8]
// clearance hole for M3 in the parts
m3_hole              = 3.4;           // [3:0.05:4]
// M3 socket head diameter (room is left round it), and thickness of the parts' feet
screw_head_d         = 5.5;           // [5:0.1:7]
foot_thickness       = 3;             // [2:0.5:6]

/* [Battery and electronics] */
// battery (2S ~300 mAh, GUESS until chosen): along, across, height
battery_size         = [30, 57, 20];
// gap from the rear axle to the battery's front face (calc sheets: battery centre no further back than x -118)
battery_gap          = 21;            // [10:0.5:40]
// robot PCB (not designed yet): along, across
pcb_size             = [47, 60];
// PCB rear edge position, and the spacer height under it
pcb_rear_x           = 16;            // [-20:0.5:60]
pcb_spacer_height    = 6;             // [3:0.5:15]

/* [Hidden] */
$fn = 40;
function starts(s, p) = len(s) >= len(p) && [for (i = [0 : len(p) - 1]) s[i]] == [for (i = [0 : len(p) - 1]) p[i]];
printing = starts(part, "print_");   // print parts leave the screw-head ghosts out

include <lib/derived.scad>
include <lib/honeycomb.scad>
include <lib/shapes.scad>
include <parts/base.scad>
include <parts/rear.scad>
include <parts/front.scad>
include <parts/steering.scad>
include <parts/electronics.scad>
include <parts/battery.scad>
include <parts/fan.scad>

// every single part, for the whole car and the collision check
parts = ["base", "skirt", "rear_wheels", "axle", "spur", "motor", "pod", "cradle", "ballast", "battery", "beam", "cam_piece", "camera",
         "knuckles", "front_wheels", "tie_rod", "servo", "servo_tower", "horn", "drag_link", "pcb_spacers", "pcb",
         "fan", "fan_mount", "fan_esc"];
module show(n) {
    if (n == "base") p_base();                 if (n == "skirt") p_skirt();               if (n == "rear_wheels") p_rear_wheels();
    if (n == "axle") p_axle();                 if (n == "spur") p_spur();                 if (n == "motor") p_motor();
    if (n == "pod") p_pod();                   if (n == "cradle") p_cradle();             if (n == "ballast") p_ballast();
    if (n == "battery") p_battery();           if (n == "beam") p_beam();                 if (n == "cam_piece") p_cam_piece();
    if (n == "camera") p_camera();             if (n == "knuckles") p_knuckles();         if (n == "front_wheels") p_front_wheels();
    if (n == "tie_rod") p_tie_rod();           if (n == "servo") p_servo();               if (n == "servo_tower") p_servo_tower();
    if (n == "horn") p_horn();                 if (n == "drag_link") p_drag_link();       if (n == "pcb_spacers") p_pcb_spacers();
    if (n == "pcb") p_pcb();                   if (n == "fan") p_fan();                   if (n == "fan_mount") p_fan_mount();
    if (n == "fan_esc") p_fan_esc();
}
// what comes off the printer as one piece
module print(n) {
    if (n == "print_base")        { p_base(); p_skirt(); }      // print upside down (top face on the bed)
    if (n == "print_pod")         { p_pod(); p_cradle(); }
    if (n == "print_front")       { p_beam(); p_cam_piece(); }
    if (n == "print_servo_tower") p_servo_tower();
    if (n == "print_pcb_spacers") p_pcb_spacers();
    if (n == "print_fan_mount")   p_fan_mount();
    if (n == "print_knuckles")    p_knuckles();
}
if (part == "all") for (n = parts) show(n);
else if (printing) print(part);
else show(part);
