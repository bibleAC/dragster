// Wheel with a cast polyurethane tyre, the mould to cast it, and a 3-wheel sled to measure grip on the vinyl.
// Units mm. Print the hub outer face down, the mould parts flat side down; no supports anywhere.
// Casting: release agent on the mould (not on the hub), hub on the pin, lid bolted on (3x M3), pour through the
// sprue until the vents overflow, cure, take the lid off and push the wheel out through the three floor holes.

/* [View] */
// what to show or export
part = "assembly";   // [hub, front_spacers, mould_cup, mould_lid, mould, sled, assembly, section]
// which wheel
wheel = "rear";      // [rear, front]

/* [Tyre] */
// rear: diameter over the tyre, width
rear_diameter      = 50;            // [30:1:80]
rear_width         = 12;            // [6:0.5:24]
// front: diameter over the tyre, width
front_diameter     = 36;            // [24:1:60]
front_width        = 8;             // [4:0.5:20]
// cast tyre thickness (Shore 20A polyurethane)
tyre_thickness     = 3;             // [1.5:0.5:6]
// number of axial keys that stop the tyre slipping on the hub
key_count          = 16;            // [0:2:32]
// key depth into the hub
key_depth          = 1.5;           // [0.5:0.25:3]
// groove round the middle that stops the tyre peeling off
groove_depth       = 1;             // [0:0.25:2]

/* [Hub] */
// axle diameter, and the extra room in the bore
axle_diameter      = 4;             // [2:0.1:8]
bore_clearance     = 0.15;          // [0:0.05:0.5]
// flat on the axle (D bore); 0 = round bore
axle_flat          = 0.5;           // [0:0.1:1.5]
// hub boss round the axle
hub_boss_d         = 12;            // [8:0.5:20]
// rear hub extension on the inner side, outside the rim: holds the grub screw (so the hex key reaches it),
// and ends in a 1 mm lip that runs on the bearing's inner race; same value as the chassis layout
hub_extension      = 8;             // [0:0.5:12]
// front hub: two bearings on an M3 screw axle (the car), or locked on the D-flat axle (sled test with front wheels)
front_bore         = "bearings";    // [bearings, D-flat]
// front bearings, 683ZZ: bore, outside, width; extra room on the seat (0 = press fit)
bearing            = [3, 7, 3];
bearing_clearance  = 0.05;          // [0:0.01:0.3]
// web between boss and rim, rim under the tyre, and lightening holes in the web
web_thickness      = 2.0;           // [1.2:0.2:6]
rim_thickness      = 2.0;           // [1.5:0.25:5]
web_holes          = 6;             // [0:1:8]
// M3 grub screw with a captive nut, to lock the hub on the D-flat axle
grub_screw         = true;
m3_hole            = 3.2;           // [2.8:0.05:3.6]
nut_width          = 5.6;           // [5.2:0.05:6.2]
nut_thickness      = 2.6;           // [2:0.1:3.5]

/* [Mould] */
// mould wall, floor and lid
mould_wall         = 4;             // [2:0.5:10]
mould_floor        = 3;             // [2:0.5:6]
lid_thickness      = 4;             // [2:0.5:8]
// sprue and vent holes in the lid
pour_hole_d        = 4;             // [2:0.5:8]
vent_count         = 3;             // [1:1:6]
// clearance of the hub on the locating pin
pin_clearance      = 0.1;           // [0:0.05:0.4]

/* [Sled] */
// sled: wheelbase, track, plate thickness, room round the wheels in their slots
sled_wheelbase     = 110;           // [60:1:200]
sled_track         = 80;            // [40:1:150]
sled_thickness     = 4;             // [3:0.5:8]
slot_clearance     = 1.5;           // [0.5:0.1:4]
// total test mass (sled + wheels + ballast) and the pull it should hold
test_mass          = 710;           // [100:10:2000]
// ballast tray inside size: length, width, rim height
tray_size          = [60, 50, 25];

/* [Hidden] */
$fn = 96;
// short names used inside the code
D_rear = rear_diameter;
w_rear = rear_width;
D_front = front_diameter;
w_front = front_width;
tyre_t = tyre_thickness;
keys = key_count;
key_d = key_depth;
lock_groove = groove_depth;
axle_d = axle_diameter;
bore_clr = bore_clearance;
d_flat = axle_flat;
hub_d = hub_boss_d;
hub_ext = hub_extension;
web_t = web_thickness;
rim_t = rim_thickness;
holes = web_holes;
grub = grub_screw;
m3_clear = m3_hole;
nut_af = nut_width;
nut_h = nut_thickness;
lid_t = lid_thickness;
sprue_d = pour_hole_d;
vents = vent_count;
pin_clr = pin_clearance;
bearing_clr = bearing_clearance;
sled_wb = sled_wheelbase;
sled_tr = sled_track;
sled_t = sled_thickness;
slot_clr = slot_clearance;
tray = tray_size;

R6 = function(af) af / sqrt(3);
D = wheel == "rear" ? D_rear : D_front;
brg = wheel == "front" && front_bore == "bearings";      // bearing hub: no grub screw, no extension
ext = brg ? 0 : hub_ext;
use_grub = grub && !brg;
w = wheel == "rear" ? w_rear : w_front;
D_hub = D - 2 * tyre_t;
D_in = D_hub - 2 * rim_t - 2 * key_d;
echo(str(wheel, " wheel: hub Ø", D_hub, ", tyre Ø", D, " x ", w, ", tyre volume ", round(PI / 4 * (D * D - D_hub * D_hub) * w / 1000 * 10) / 10, " cm³ (plus keys)"));
assert(D_in > hub_d + 6, "no room for the web");

module bore2d(clr = bore_clr) difference() {
    circle(d = axle_d + 2 * clr, $fn = 48);
    if (d_flat > 0) translate([axle_d / 2 + clr - d_flat, -axle_d]) square([axle_d, 2 * axle_d]);
}
ext_d = use_grub ? max(hub_d, 2 * norm([axle_d / 2 + 1.2 + nut_h + 1.2, nut_af / 2 + 1.2])) : hub_d;
// hub: axis z, outer face (web side) at z = 0
module hub() difference() {
    union() {
        difference() {
            cylinder(d = D_hub, h = w);
            translate([0, 0, -1]) cylinder(d = D_in, h = w + 2);
            // axial dovetail keys: wider at the bottom so the rubber locks in
            if (keys > 0) for (k = [0 : keys - 1]) rotate(k * 360 / keys) translate([D_hub / 2, 0, -1])
                linear_extrude(w + 2) polygon([[0.01, -1], [-key_d, -1.5], [-key_d, 1.5], [0.01, 1]]);
            // groove round the middle
            if (lock_groove > 0) translate([0, 0, w / 2 - 1.5]) difference() { cylinder(d = D_hub + 1, h = 3); translate([0, 0, -1]) cylinder(d = D_hub - 2 * lock_groove, h = 5); }
        }
        difference() {
            cylinder(d = D_in + 0.01, h = web_t);
            r_holes = (D_in / 2 + hub_d / 2) / 2;
            af = min(D_in / 2 - hub_d / 2 - 3, 2 * PI * r_holes / max(holes, 1) - 2.4);
            if (holes > 0) for (a = [0 : 360 / holes : 359]) rotate(a) translate([r_holes, 0, -1]) rotate(30) cylinder(r = R6(af), h = web_t + 2, $fn = 6);
        }
        cylinder(d = hub_d, h = w);
        if (ext > 1) {
            translate([0, 0, w - 0.01]) cylinder(d = ext_d, h = ext - 1 + 0.01);            // extension, thick enough round the nut
            translate([0, 0, w + ext - 1.01]) cylinder(d = axle_d + 2, h = 1.01);           // lip on the bearing's inner race
        }
    }
    if (brg) {
        for (z = [-0.01, w - bearing[2] + 0.01]) translate([0, 0, z]) cylinder(d = bearing[1] + 2 * bearing_clr, h = bearing[2]);   // bearing seats
        translate([0, 0, -1]) cylinder(d = bearing[0] + 0.6, h = w + 2);
    } else translate([0, 0, -1]) linear_extrude(w + ext + 2) bore2d();
    if (use_grub) {
        // on the hub extension if it's long enough for the nut, else in the middle of the hub
        zg = ext - 1 >= nut_af + 1 ? w + (ext - 1) / 2 : (w + ext) / 2;
        translate([0, 0, zg]) rotate([0, 90, 0]) cylinder(d = m3_clear, h = ext_d, $fn = 24);
        translate([axle_d / 2 + 1.2, -nut_af / 2, zg]) cube([nut_h, nut_af, w + ext]);   // nut slot, from the inner end
        translate([axle_d / 2 + 1.2, 0, zg]) rotate([0, 90, 0]) rotate(30) cylinder(r = R6(nut_af), h = nut_h, $fn = 6);
    }
}
// cast tyre (what the mould makes), for the pictures and the volume
module tyre() color("#1b1b1b") difference() {
    cylinder(d = D, h = w);
    translate([0, 0, -1]) cylinder(d = D_hub - 0.01, h = w + 2);
}
// mould: a cup with the tyre cavity, a D pin that centres the hub, a lid with sprue and vents.
// The hub stands outer face down on the cup floor; the lid presses its inner face (and closes the cavity).
mould_od = D + 2 * mould_wall;
push_ang = keys > 0 ? [for (i = [0 : 2]) (round(i * keys / 3) + 0.5) * 360 / keys] : [60, 180, 300];
bolt_r = D / 2 + mould_wall / 2 + 2;
module mould_cup() union() {
    difference() {
        union() {
            cylinder(d = mould_od, h = mould_floor + w);
            for (a = [0, 120, 240]) rotate(a) translate([bolt_r, 0, 0]) cylinder(d = 9, h = mould_floor + w);   // bolt lugs
        }
        translate([0, 0, mould_floor]) cylinder(d = D, h = w + 1);                                             // cavity
        for (a = [0, 120, 240]) rotate(a) translate([bolt_r, 0, -1]) cylinder(d = 3.3, h = 40, $fn = 24);
        for (a = push_ang) rotate(a) translate([(D_in + D_hub - 2 * key_d) / 4, 0, -1]) cylinder(d = 3, h = mould_floor + 2, $fn = 24);   // push-out holes under the hub rim, between keys
    }
    translate([0, 0, mould_floor - 0.01]) pin();                                                                 // pin that centres the hub
}
// locating pin: the hub's D bore, or for a bearing hub a step into the bottom bearing seat
module pin() if (brg) { cylinder(d = bearing[1] - 2 * pin_clr, h = bearing[2]); cylinder(d = bearing[0] + 0.6 - 2 * pin_clr, h = w + 3); }
             else linear_extrude(w + ext + 3) bore2d(-pin_clr);
module mould_lid() difference() {
    union() {
        cylinder(d = mould_od, h = lid_t);
        for (a = [0, 120, 240]) rotate(a) translate([bolt_r, 0, 0]) cylinder(d = 9, h = lid_t);
    }
    translate([0, 0, -1]) cylinder(d = ext_d + 0.6, h = ext + 1);   // room for the hub's extension
    translate([0, 0, -1]) linear_extrude(lid_t + 2) if (brg) circle(d = bearing[0] + 1.2); else bore2d(0.3);   // pin passes through
    r_cav = (D + D_hub) / 4;
    translate([r_cav, 0, -1]) cylinder(d = sprue_d, h = lid_t + 2, $fn = 32);                     // pour here
    for (k = [1 : vents]) rotate(180 + (k - (vents + 1) / 2) * 40) translate([r_cav, 0, -1]) cylinder(d = 1.5, h = lid_t + 2, $fn = 16);   // vents opposite
    for (a = [0, 120, 240]) rotate(a) translate([bolt_r, 0, -1]) cylinder(d = 3.3, h = lid_t + 2, $fn = 24);
}
// sled: three locked wheels on stubs of the real D-flat axle, ballast tray in the middle, pull ring at axle height
sled_pos = [[sled_wb, 0], [0, sled_tr / 2], [0, -sled_tr / 2]];
slot = [D + 2 * slot_clr, w + ext + 2 * slot_clr];
module sled() {
    z0 = D / 2 - sled_t / 2;
    difference() {
        union() {
            translate([0, 0, z0]) linear_extrude(sled_t) offset(r = 4) offset(delta = -4)
                hull() for (p = sled_pos) translate(p) square([slot[0] + 12, slot[1] + 12], center = true);
            for (p = sled_pos, s = [-1, 1]) translate([p[0], p[1] + s * (slot[1] / 2 + 3), D / 2]) rotate([90, 0, 0]) cylinder(d = 12, h = 6, center = true);
            translate([sled_wb + slot[0] / 2 + 6, 0, D / 2]) rotate([0, 90, 0]) difference() { cylinder(d = 14, h = 6); translate([0, 0, -1]) cylinder(d = 7, h = 8); }
            // ballast tray with a rim, strap slots in the rim
            translate([sled_wb / 2 - 6 - tray[0] / 2 - 2, -tray[1] / 2 - 2, z0 + sled_t - 0.01]) difference() {
                cube([tray[0] + 4, tray[1] + 4, tray[2]]);
                translate([2, 2, 0]) cube([tray[0], tray[1] + 0, tray[2] + 1]);
                for (x = [tray[0] / 4, 3 * tray[0] / 4]) translate([x, -1, tray[2] - 8]) cube([6, tray[1] + 6, 4]);
            }
        }
        for (p = sled_pos) {
            translate([p[0], p[1], z0 - 1]) linear_extrude(sled_t + 2) square(slot, center = true);
            translate([p[0], p[1], D / 2]) rotate([90, 0, 0]) rotate(90) linear_extrude(slot[1] + 20, center = true) bore2d();
            translate([p[0], p[1], D / 2 - 8]) cube([slot[0], slot[1], 16], center = true);
        }
    }
}
echo(str("sled test: total ", test_mass, " g (", round(test_mass / 3), " g per wheel); tilt test angle at mu = 1.2: ", round(atan(1.2)), "°"));
module wheel_on_sled(p) translate([p[0], p[1] + w / 2, D / 2]) rotate([90, 0, 0]) { color("Gainsboro") hub(); tyre(); }

// front axle spacers: a tube between the two bearings' inner rings, and a washer under the M3 head
module front_spacers() for (k = [0, 1]) translate([k * 8, 0, 0]) difference() {
    cylinder(d = bearing[0] + 1.5, h = k == 0 ? front_width - 2 * bearing[2] : 1);
    translate([0, 0, -1]) cylinder(d = bearing[0] + 0.4, h = 10, $fn = 24);
}
if (part == "hub") hub();
if (part == "front_spacers") front_spacers();
if (part == "mould_cup") mould_cup();
if (part == "mould_lid") mould_lid();
if (part == "mould") { color("Orange", 0.5) mould_cup(); translate([0, 0, mould_floor]) { color("Gainsboro") hub(); tyre(); } color("Orange", 0.5) translate([0, 0, mould_floor + w + 10]) mould_lid(); }
if (part == "sled") sled();
if (part == "assembly") { color("Orange") sled(); for (p = sled_pos) wheel_on_sled(p); }
if (part == "section") difference() { union() { color("Orange", 0.6) mould_cup(); translate([0, 0, mould_floor]) { color("Gainsboro") hub(); tyre(); } color("Orange", 0.6) translate([0, 0, mould_floor + w]) mould_lid(); } translate([-100, 0, -50]) cube(200); }
