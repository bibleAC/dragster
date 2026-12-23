// OV7725 (no-FIFO, 2x10 header) camera holder + desk test stand — all parts in one file
//
// Robot mount: "cradle" (camera PCB screws onto it) + "fork" (bolts to the chassis).
//   Tilt with the arc-slot lock screw; engraved scale on the +X arm (0° = ahead, 90° = down).
// Desk stand:  "stand" (foot + slotted upright with height scale) + "carriage" (slides on the
//   upright, the fork bolts onto its shelf). Height scale = camera pivot height above the desk,
//   read level with the top of the carriage shelf.
//
// Hardware (socket head cap screws are fine everywhere):
//   camera -> cradle : 2x M2.5x16 + washers + nuts, right through (nut on the back of the cradle)
//                      or 2x M2.5x6 into M2.5 heat-set inserts (cam_fixing = "insert")
//   pivot + lock     : 4x M3x12 + washers + nuts, one pivot and one lock screw per side.
//                      Head on the cradle ear (outside), through the fork arm, nut on the arm's
//                      inner face. Nothing threads into the cradle. Nyloc nuts on the pivots.
//   carriage clamp   : 2x M3x16 + washers + nuts (heads behind the upright)
//   fork -> shelf    : 2x M3x10 + nuts     (nuts trapped under the shelf)
//   fork -> robot    : 2x M3, length = base_t + chassis + nut
//
// Export each part:  openscad -o <part>.stl -D 'part="<part>"' holder.scad
//
// Note: only the variables above the first module show up in the Customizer, so every
// parameter lives up here; derived values are in the [Hidden] tab.

/* [View] */
// Part to show or export
part        = "desk";  // [cradle:Cradle, fork:Fork, stand:Desk stand, carriage:Carriage, robot:Robot mount (fork + cradle), desk:Desk setup (everything)]
// Camera tilt for the preview (0 = ahead, 90 = down)
tilt        = 50;      // [-10:5:90]
// Carriage height on the stand for the preview (mm)
slide       = 40;      // [0:5:150]
// Show the camera module in assembly views
show_camera = true;
// Show the A4 sheet and track line in the desk view
show_track  = true;
// Opacity of the camera / paper in the preview (1 = solid)
ghost_alpha = 0.35;    // [0.1:0.05:1]

/* [Camera module] */
// PCB width (X)
pcb_w        = 35.0;
// PCB height (Y). The camera mounts header-side DOWN the cradle (-Y), i.e. upside down:
// flip the image in firmware (COM3 VFLIP + MIRROR)
pcb_h        = 35.0;
pcb_t        = 1.6;
// Mounting hole centres from the PCB centre, +Y = away from the header (MEASURE)
cam_holes    = [[-14.0, 14.0], [14.0, 14.0]];
// How the camera screws hold in the standoffs
cam_fixing   = "nut";   // [nut:Through hole + nut on the back, insert:M2.5 heat-set insert]
// M2.5 clearance hole
cam_clear_d  = 2.8;
// M2.5 insert hole diameter and depth (check your inserts' datasheet)
cam_insert_d = 3.4;
cam_insert_l = 4.0;
// Notch width for the 2x10 header (25.4) + Dupont housings
header_w     = 30.0;
// Notch depth from the header edge
header_h     = 12.0;
// Lens holder, preview only
lens_w       = 14;
lens_h       = 12;
// Lens holder distance from the PCB edge opposite the header
lens_from_edge = 3;

/* [Cradle] */
// Inside width between the printed fork arms (do not change: the fork is printed)
fork_gap_w   = 44.8;
// Gap between the PCB edge and the side of the cradle block
pcb_side_gap = 0.5;
// Ears: plates outside the fork arms that carry the pivot + lock screws
ear_t        = 4.0;
ear_gap      = 0.4;     // ear to arm clearance
boss_r       = 4.5;     // material around the ear holes
// Cross-bar joining the ears, beyond the reach of the fork arms
bar_w        = 4.0;
bar_gap      = 2.0;     // bar distance past the PCB's header edge (clears the Dupont housings)
// Wall under the ear holes (sets the block thickness)
bolt_wall    = 1.8;
// Block above the ear-hole height
top_wall     = 1.3;
// Gap behind the PCB for back-side parts and solder joints
standoff_h   = 4.0;
standoff_d   = 6.0;
// Lock screw distance from the pivot (fixed by the printed fork's slot)
lock_r       = 12.0;
// Rest pads beside the header notch
pad_l        = 4.0;
pad_edge     = 2.0;     // pad distance from the header edge
pad_gap      = 0.5;     // pad distance from the notch

/* [Fork] */
arm_gap      = 0.4;
arm_t        = 4.0;
// Pivot height above the chassis
pivot_h      = 26.0;
base_t       = 4.0;
// Base length along Y (forward)
base_len     = 34.0;
// Base ends this far in front of the pivot (≤ 0 so the camera doesn't see it)
base_front   = 0.0;
tilt_min     = -10;
tilt_max     = 90;
// Arm radius around the pivot (room for the angle scale)
arm_r        = 24.0;
// Arc slot drawing step (degrees)
slot_step    = 2;
// Chassis slots: X offset from centre and travel each way
base_slot_x  = 10;
base_slot_travel = 6;

/* [Angle scale] */
scale_step   = 10;      // tick every N degrees
scale_major  = 30;      // number every N degrees
tick_offset  = 3.8;     // ticks start this far outside the lock radius
tick_major   = 4.0;
tick_minor   = 2.5;
tick_w       = 0.8;
angle_label_offset = 9.6;
angle_label_size   = 3;

/* [Desk stand] */
up_w         = 50;      // upright width
up_t         = 8;       // upright thickness
up_h         = 200;     // upright height
slot_x       = 6;       // slot position (left side carries the scale)
slot_z0      = 8;
slot_z1      = 195;
foot_w       = 110;
// Foot goes BEHIND the upright so the desk in front stays clear
foot_d       = 100;
foot_t       = 5;
gusset_t     = 4;
gusset_frac  = 0.55;    // gusset height as a fraction of the upright
// Ballast pockets in the foot (coins / M8 washers)
ballast_d    = 26;
ballast_depth = 3;
ballast_x    = 30;
ballast_from_back = 25;

/* [Height scale] */
hs_margin    = 1;       // ticks start this far from the upright edge
hs_tick_every  = 5;
hs_major_every = 10;
hs_label_every = 20;
hs_tick_major  = 9;
hs_tick_minor  = 5;
hs_label_x     = 11;
hs_label_size  = 4;
hs_top_margin  = 8;

/* [Carriage] */
car_w        = 24;
car_t        = 6;
car_h        = 48;
hole_dz      = [16, 38];   // clamp screw heights in the carriage
shelf_t      = 6;
pivot_y      = 44;         // pivot distance in front of the upright face
shelf_extra  = 2;          // shelf runs this far past the pivot
fillet_r     = 3;

/* [Hardware] */
m3_clear     = 3.4;
nut_af       = 5.7;     // M3 nut across flats + clearance
nut_h        = 2.6;     // M3 nut (2.4) + clearance
engrave_d    = 0.6;     // depth of all engraved marks
label_font   = "DejaVu Sans:style=Bold";

/* [Desk preview] */
paper        = [297, 210];  // A4 landscape
paper_t      = 0.5;
line_w       = 8;
line_t       = 0.2;

/* [Hidden] */
$fn         = 64;
cut         = 1;        // overcut so boolean cuts never leave skins
arm_in      = fork_gap_w/2;
block_w     = pcb_w + 2*pcb_side_gap;
pivot_z     = bolt_wall + m3_clear/2;          // pivot axis above the cradle bottom
block_t     = pivot_z + m3_clear/2 + top_wall; // solid block the bolts run through
// camera shifted along the cradle so the lens sits over the pivot (keeps its swing small)
pcb_y       = -(pcb_h/2 - lens_from_edge - lens_w/2);
pcb_y0      = pcb_y - pcb_h/2;                 // PCB header edge
block_y1    = pcb_y + pcb_h/2;
bar_y1      = pcb_y0 - bar_gap;                // cross-bar inner edge
bar_y0      = bar_y1 - bar_w;
arm_out     = arm_in + arm_t;
ear_x0      = arm_out + ear_gap;
ear_x1      = ear_x0 + ear_t;
pcb_rest_z  = block_t + standoff_h;
fork_w      = 2 * arm_out;
shelf_d     = pivot_y + shelf_extra;
base_slot_y = base_front - base_len/2;    // centre of the chassis slots, from the pivot

// ================= HELPERS =================
// Hex prism for nut traps
module hex_nut(h, af = nut_af) rotate([0, 0, 30]) cylinder(d = af / cos(30), h = h, $fn = 6);

// ================= CRADLE =================
// Clevis: the camera block sits between the fork arms, the ears sit outside them.
// Pivot + lock screws: head on the ear, through the arm, nut on the arm's inner face.
// The cross-bar joins block and ears beyond the arms' reach, so the cradle can tilt freely.
module cradle() {
    through = cam_fixing == "nut";
    hole_d  = through ? cam_clear_d : cam_insert_d;
    hole_l  = through ? pcb_rest_z + cut : cam_insert_l;
    ear_top = pivot_z + boss_r;
    difference() {
        union() {
            // camera block (between the arms), running back to the cross-bar
            translate([-block_w/2, bar_y0, 0]) cube([block_w, block_y1 - bar_y0, block_t]);
            // cross-bar
            translate([-ear_x1, bar_y0, 0]) cube([2*ear_x1, bar_w, block_t]);
            // ears, flat on the bed
            for (sx = [-1, 1]) translate([sx > 0 ? ear_x0 : -ear_x1, 0, 0]) intersection() {
                hull() {
                    translate([0, bar_y0, 0]) cube([ear_t, bar_w, block_t]);
                    for (y = [0, lock_r]) translate([0, y, pivot_z]) rotate([0, 90, 0]) cylinder(r = boss_r, h = ear_t);
                }
                translate([-cut, bar_y0 - cut, 0]) cube([ear_t + 2*cut, lock_r + boss_r - bar_y0 + 2*cut, max(ear_top, block_t) + cut]);
            }
            // standoffs at the camera holes
            for (h = cam_holes) translate([h[0], pcb_y + h[1], 0]) cylinder(d = standoff_d, h = pcb_rest_z);
            // rest pads beside the header (no screw, stop the PCB rocking)
            pad_x0 = header_w/2 + pad_gap;
            pad_w  = pcb_w/2 - pad_x0;
            for (sx = [-1, 1]) translate([sx > 0 ? pad_x0 : -pad_x0 - pad_w, pcb_y0 + pad_edge, 0])
                cube([pad_w, pad_l, pcb_rest_z]);
        }
        // camera screw holes: through (nut on the back) or blind for an insert
        for (h = cam_holes) translate([h[0], pcb_y + h[1], pcb_rest_z - hole_l])
            cylinder(d = hole_d, h = hole_l + cut);
        // header notch, from the cross-bar to header_h into the PCB
        translate([-header_w/2, bar_y1, -cut]) cube([header_w, pcb_y0 + header_h - bar_y1, pcb_rest_z + 2*cut]);
        // pivot + lock holes in the ears
        for (sx = [-1, 1], y = [0, lock_r])
            translate([sx > 0 ? ear_x0 - cut : -ear_x1 - cut, y, pivot_z]) rotate([0, 90, 0])
                cylinder(d = m3_clear, h = ear_t + 2*cut);
    }
}

// ================= FORK =================
module arm_profile() {       // 2D in (Y, Z)
    clip = base_len + 2*arm_r;
    difference() {
        hull() {
            translate([base_front - base_len, 0]) square([base_len, base_t]);
            translate([0, pivot_h]) circle(r = arm_r);
        }
        translate([-clip, -clip]) square([2*clip, clip]);   // nothing below the base
        translate([0, pivot_h]) circle(d = m3_clear);
        // arc slot for the lock screw (it sits at angle -90 - tilt about the pivot)
        for (t = [tilt_min : slot_step : tilt_max - slot_step]) hull() {
            translate([0, pivot_h]) rotate(-90 - t) translate([lock_r, 0]) circle(d = m3_clear);
            translate([0, pivot_h]) rotate(-90 - t - slot_step) translate([lock_r, 0]) circle(d = m3_clear);
        }
    }
}

// Angle scale, 2D in (Y, Z). Read it at the centre of the lock screw.
module angle_scale_2d() {
    for (t = [ceil(tilt_min / scale_step) * scale_step : scale_step : tilt_max]) {
        major = (t % scale_major == 0);
        translate([0, pivot_h]) rotate(-90 - t) translate([lock_r + tick_offset, -tick_w/2])
            square([major ? tick_major : tick_minor, tick_w]);
        if (major)
            translate([0, pivot_h]) rotate(-90 - t) translate([lock_r + angle_label_offset, 0]) rotate(90 + t)
                text(str(t), size = angle_label_size, halign = "center", valign = "center", font = label_font);
    }
}

module fork() {
    // arms (angle scale engraved on the outside of the +X arm)
    for (sx = [-1, 1]) translate([sx > 0 ? arm_in : -arm_out, 0, 0])
        difference() {
            rotate([90, 0, 90]) linear_extrude(arm_t) arm_profile();
            if (sx > 0) translate([arm_t - engrave_d, 0, 0]) rotate([90, 0, 90])
                linear_extrude(engrave_d + cut) angle_scale_2d();
        }
    // base with chassis slots
    difference() {
        translate([-arm_out, base_front - base_len, 0]) cube([fork_w, base_len, base_t]);
        for (sx = [-1, 1]) hull() for (dy = [-base_slot_travel, base_slot_travel])
            translate([sx*base_slot_x, base_slot_y + dy, -cut]) cylinder(d = m3_clear, h = base_t + 2*cut);
    }
}

// ================= STAND =================
module scale_marks() {
    // engraved on the front face, left of the slot. Label = pivot height above the desk.
    first = ceil((slot_z0 + pivot_h) / hs_tick_every) * hs_tick_every;
    for (lab = [first : hs_tick_every : up_h - hs_top_margin + pivot_h]) {
        z = lab - pivot_h;                    // shelf top at z  ->  pivot at z + pivot_h
        major = (lab % hs_major_every == 0);
        translate([-up_w/2 + hs_margin, -engrave_d, z - tick_w/2])
            cube([major ? hs_tick_major : hs_tick_minor, engrave_d + cut, tick_w]);
        if (lab % hs_label_every == 0)
            translate([-up_w/2 + hs_label_x, cut, z - hs_label_size/2]) rotate([90, 0, 0]) mirror([1, 0, 0])
                linear_extrude(engrave_d + cut) text(str(lab), size = hs_label_size, halign = "right", font = label_font);
    }
}

module stand() {
    difference() {
        union() {
            // upright (front face at y = 0)
            translate([-up_w/2, -up_t, 0]) cube([up_w, up_t, up_h]);
            // foot behind it
            translate([-foot_w/2, -foot_d, 0]) cube([foot_w, foot_d, foot_t]);
            // gussets, flush with the upright's sides
            for (sx = [-1, 1]) translate([sx*(up_w/2 - gusset_t/2) - gusset_t/2, -up_t, 0])
                rotate([90, 0, 90]) linear_extrude(gusset_t)
                    polygon([[0, 0], [-(foot_d - up_t), 0], [0, up_h * gusset_frac]]);
        }
        // adjustment slot
        hull() for (z = [slot_z0, slot_z1])
            translate([slot_x, cut, z]) rotate([90, 0, 0]) cylinder(d = m3_clear, h = up_t + 2*cut);
        scale_marks();
        // ballast pockets
        for (sx = [-1, 1]) translate([sx*ballast_x, -foot_d + ballast_from_back, foot_t - ballast_depth])
            cylinder(d = ballast_d, h = ballast_depth + cut);
    }
}

// ================= CARRIAGE =================
module carriage() {
    // vertical plate against the upright's front face (y = 0), shelf at the bottom
    difference() {
        union() {
            translate([slot_x - car_w/2, 0, 0]) cube([car_w, car_t, car_h]);
            translate([-fork_w/2, 0, 0]) cube([fork_w, shelf_d, shelf_t]);
            // fillet between plate and shelf
            translate([slot_x - car_w/2, car_t, shelf_t]) rotate([0, 90, 0])
                linear_extrude(car_w) polygon([[0, 0], [0, fillet_r], [-fillet_r, 0]]);
        }
        // clamp holes + nut traps on the front
        for (z = hole_dz) {
            translate([slot_x, -cut, z]) rotate([-90, 0, 0]) cylinder(d = m3_clear, h = car_t + 2*cut);
            translate([slot_x, car_t - nut_h, z]) rotate([-90, 0, 0]) hex_nut(nut_h + cut);
        }
        // fork mounting holes (lined up with the fork's chassis slots) + nut traps underneath
        for (sx = [-1, 1]) translate([sx*base_slot_x, pivot_y + base_slot_y, -cut]) {
            cylinder(d = m3_clear, h = shelf_t + 2*cut);
            hex_nut(nut_h + cut);
        }
    }
}

// ================= PREVIEW HELPERS =================
// Real (coloured, translucent) geometry instead of the % modifier, so viewers that only
// show rendered/exported meshes — like the VS Code preview — still draw it.
module camera_module() {
    translate([-pcb_w/2, pcb_y - pcb_h/2, pcb_rest_z]) {
        cube([pcb_w, pcb_h, pcb_t]);
        translate([pcb_w/2 - lens_w/2, pcb_h - lens_from_edge - lens_w, pcb_t]) cube([lens_w, lens_w, lens_h]);
    }
}

module robot_assembly() {
    color("SteelBlue") fork();
    translate([0, 0, pivot_h]) rotate([-90 - tilt, 0, 0]) translate([0, 0, -pivot_z]) {
        color("Orange") cradle();
        if (show_camera) color("DimGray", ghost_alpha) camera_module();
    }
}

// ================= OUTPUT =================
if      (part == "cradle")   cradle();
else if (part == "fork")     fork();
else if (part == "stand")    stand();
else if (part == "carriage") carriage();
else if (part == "robot")    robot_assembly();
else {
    color("SlateGray") stand();
    translate([0, 0, slide]) {
        color("DarkSeaGreen") carriage();
        translate([0, pivot_y, shelf_t]) robot_assembly();
    }
    if (show_track) {
        color("White", ghost_alpha) translate([-paper[0]/2, 0, -paper_t]) cube([paper[0], paper[1], paper_t]);
        color("Black") translate([-line_w/2, 0, 0]) cube([line_w, paper[1], line_t]);
    }
}