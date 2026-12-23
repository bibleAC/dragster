// Dragster chassis layout study v2: real honeycomb base, parts clamped on cells.
// X forward, Y left, Z up, z = 0 is the track. Blocks are stand-ins, not final parts.

/* [View] */
// which part to show; "all" shows the whole car (single parts are for the collision check)
part  = "all";
// steering angle of the left wheel, to see the linkage move and check clearances
steer = 0;         // [-25:1:25]

/* [Layout] */
wb        = 150;     // wheelbase
x_f       = 70;      // front axle
track_r   = 100;     // rear wheel centres
track_f   = 112;     // front wheel centres
y_kp      = 42;      // kingpins across the car
D_r       = 50;      // rear wheel over the O-rings
D_f       = 36;      // front wheel over the O-rings
pz0       = 9;       // base underside above the track
y_spur    = 21.5;    // spur gear position across the car
mesh      = 15.25;   // pinion-spur centre distance (0.5 module, 10T/51T)
mang      = 30;      // motor raised this far above the axle line
x_servo   = -5;      // servo output shaft, mid-car for the weight split
y_servo   = 20;      // servo output shaft across the car
r_horn    = 15;      // servo horn radius (drag link runs at y_servo + r_horn)
z_link    = 36;      // servo horn height (drag link hangs 1.5 mm under it, clear of the tie rod)
// Camera: copy these two straight from the bench holder after testing
cam_tilt  = 50;      // [-10:1:90] tilt, read on the holder's angle scale (0 = ahead, 90 = down)
cam_z     = 55;      // [20:1:150] height, read on the stand's height scale (pivot above the desk = above the track here)
x_cam     = 96;      // lens position along the car

/* [Honeycomb] */
plate_t = 6; corner_r = 6; rim_w = 5; min_open = 3;
cell_face = 12; cell_waist = 10; taper_h = 2.5; wall_face = 1.6;
fit_clr = 0.1; standoff = 0.3; boss_trim = 0.5;

/* [Hidden] */
$fn    = 40;
x_r    = x_f - wb;
pitch  = cell_waist + wall_face + (cell_face - cell_waist);
col_dx = pitch * sqrt(3) / 2;
ptop   = pz0 + plate_t;
// outline: 80 wide, tapering to 64 at the nose, notch at the rear for the spur
outline_pts = [[-100, -40], [40, -40], [100, -32], [100, 32], [40, 40], [-100, 40],
               [-100, y_spur + 9], [x_r + 17, y_spur + 9], [x_r + 17, y_spur - 9], [-100, y_spur - 9]];

function R(f) = f / sqrt(3);
function cell_pos(i, j) = [i * col_dx, j * pitch + (i % 2 == 0 ? 0 : pitch / 2)];
function near_cell(x, y) = let(i = round(x / col_dx)) cell_pos(i, round((y - (i % 2 == 0 ? 0 : pitch / 2)) / pitch));

module cell_shape(ext = 0)
    rotate_extrude($fn = 6) polygon([
        [0, -ext], [R(cell_face), -ext], [R(cell_face), 0], [R(cell_waist), taper_h],
        [R(cell_waist), plate_t - taper_h], [R(cell_face), plate_t],
        [R(cell_face), plate_t + ext], [0, plate_t + ext]]);
module outline(inset = 0)
    offset(r = -inset) offset(r = corner_r) offset(r = -2*corner_r) offset(r = corner_r) polygon(outline_pts);
function seg_dist(p, a, b) = let(ab = b - a, t = max(0, min(1, ((p - a) * ab) / (ab * ab)))) norm(p - (a + t * ab));
function inside(p, pts) = let(n = len(pts), hits = [for (i = [0 : n - 1]) let(a = pts[i], b = pts[(i + 1) % n])
    if ((a[1] > p[1]) != (b[1] > p[1]) && p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) 1]) len(hits) % 2 == 1;
function outline_sd(p, inset) = let(n = len(outline_pts),
    d = min([for (i = [0 : n - 1]) seg_dist(p, outline_pts[i], outline_pts[(i + 1) % n])])) (inside(p, outline_pts) ? -d : d) + inset;
function cell_keep(c) = cell_face/2 - outline_sd(c, rim_w) >= min_open;
// a part may only clamp on a whole cell (not one clipped by the rim)
function cell_whole(c) = outline_sd(c, rim_w) <= -R(cell_face);

module base()
    translate([0, 0, pz0]) difference() {
        linear_extrude(plate_t) outline();
        intersection() {
            translate([0, 0, -1]) linear_extrude(plate_t + 2) outline(rim_w);
            for (i = [-10 : 10], j = [-4 : 4]) let(c = cell_pos(i, j)) if (cell_keep(c)) translate(c) cell_shape(1);
        }
    }

// ---------- styling helpers ----------
// hex lightening pattern in a 2D region (same look as the base)
module hex_windows(size = [20, 20], f = 6, w = 1.6) {
    p = f + w; dx = p * sqrt(3) / 2;
    intersection() {
        offset(delta = -2) square(size, center = true);
        for (i = [-6 : 6], j = [-6 : 6]) translate([i * dx, j * p + (i % 2 == 0 ? 0 : p / 2)]) circle(r = R(f), $fn = 6);
    }
}
// clamp flange on base cells: hex pads hulled, boss under each, screw head on top
module flange(cells, t = 3) {
    for (c = cells) assert(cell_whole(c), str("flange on a cell that isn't whole: ", c));
    pad = cell_face + wall_face - 0.4;   // each part bears on half the wall: pads on neighbouring cells don't touch
    color("Orange") translate([0, 0, ptop + standoff]) linear_extrude(t)
        hull() for (c = cells) translate(c) circle(r = R(pad), $fn = 6);
    for (c = cells) {
        // tapered boss in the top countersink, fit_clr all round, joined to the pad
        color("Orange") translate([c[0], c[1], ptop - taper_h + boss_trim])
            cylinder(r1 = R(cell_waist + (cell_face - cell_waist) * boss_trim / taper_h - 2 * fit_clr), r2 = R(cell_face - 2 * fit_clr), h = taper_h - boss_trim, $fn = 6);
        color("Orange") translate([c[0], c[1], ptop - 0.01]) cylinder(r = R(cell_face - 2 * fit_clr), h = standoff + 0.02, $fn = 6);
        // nut wedge in the bottom countersink
        color("Gold") translate([c[0], c[1], pz0 + taper_h - boss_trim]) mirror([0, 0, 1])
            cylinder(r1 = R(cell_waist + (cell_face - cell_waist) * boss_trim / taper_h - 2 * fit_clr), r2 = R(cell_face - 2 * fit_clr), h = taper_h - boss_trim, $fn = 6);
        color("Gold") translate([c[0], c[1], pz0 - standoff - 2.5]) cylinder(r = R(cell_face - 2 * fit_clr), h = 2.5 + standoff + 0.01, $fn = 6);
        color("#222") translate([c[0], c[1], ptop + standoff + t]) cylinder(d = 5.5, h = 3);
    }
}
module tyre_wheel(D, w, rings, cs, hub_col = "Gainsboro") {
    rotate([90, 0, 0]) {
        color(hub_col) difference() {
            cylinder(d = D - 2 * cs + 1.5, h = w, center = true);
            cylinder(d = 4, h = w + 2, center = true);
            for (a = [0 : 60 : 300]) rotate(a) translate([D / 4 - 1, 0, 0]) cylinder(r = R(D / 6), h = w + 2, center = true, $fn = 6);
        }
        for (k = [0 : rings - 1]) color("#1b1b1b")
            translate([0, 0, (k - (rings - 1) / 2) * (w / rings)])
                rotate_extrude($fn = 72) translate([D / 2 - cs / 2, 0]) circle(d = cs, $fn = 16);
    }
}
module spur(z = 51, m = 0.5, w = 5) {
    color("DarkOrange") rotate([90, 0, 0]) linear_extrude(w, center = true) difference() {
        union() { circle(r = m * z / 2 - 0.6 * m, $fn = 96);
                  for (k = [0 : z - 1]) rotate(k * 360 / z) translate([m * z / 2 - 0.6 * m, 0]) polygon([[-0.3, -0.8 * m], [1.6 * m, -0.35 * m], [1.6 * m, 0.35 * m], [-0.3, 0.8 * m]]); }
        circle(d = 4);
        for (a = [0 : 60 : 300]) rotate(a) translate([m * z / 4, 0]) circle(r = R(m * z / 3.2), $fn = 6);
    }
}

// ---------- the car, one module per part ----------
srv_x0 = x_servo - 30; srv_y0 = y_servo - 10;          // servo body 40 x 20, shaft 10 mm from its front end
srv_z0 = z_link + 4;                                   // servo output face (bottom, it is upside down)
y_link = y_servo + r_horn;                             // drag link line
ack = atan(y_kp / wb); arm = 15;                         // Ackermann arm angle and length
mx = x_r + mesh * cos(mang); mz = D_r / 2 + mesh * sin(mang);
pod_cells  = [cell_pos(-7, -2), cell_pos(-7, -1), cell_pos(-6, -2), cell_pos(-6, 0), cell_pos(-5, -2), cell_pos(-5, -1)];  // no whole cells left of the spur notch
spur_keep  = [[x_r - 15, y_spur - 4.5], [x_r + 15, y_spur + 4.5]];   // nothing low near the spur
beam_cells = [cell_pos(6, -1), cell_pos(6, 0), cell_pos(6, 1)];
servo_cells = [near_cell(srv_x0 - 4, y_servo), near_cell(srv_x0 + 44, y_servo)];
pcb_cells = [cell_pos(2, -1), cell_pos(2, 1), cell_pos(4, -1), cell_pos(4, 1)];   // 23.6 x 27.2 mm hole pattern
pcb_size  = [47, 60];                 // x by y; set from the real board later
pcb_x0    = 16;                       // board rear edge (servo tower leg ends at x 14)
pcb_z     = ptop + standoff + 3 + 3;  // on 3 mm stand-offs above the flanges
pcb_ctr   = [pcb_x0 + pcb_size[0] / 2, 0];
bat = [30, 57, 20];                   // 3S ~300 mAh, x by y by z
bat_x1 = x_r - 16;                    // battery front face, behind the spur
bat_z0 = D_r / 2 + 13;                // battery cradle top
pcb = 35; cam_plate_t = 2.5; cheek_t = 3;
// Same geometry as the bench cradle: the reference point is the holder's pivot axis, the PCB back
// sits cam_pcb_off in front of it along the view direction, and the PCB is shifted so the lens is on
// that axis. Header on the top edge, like on the bench, so the firmware flip settings stay the same.
cam_pcb_off = 7.0;   // holder: pcb_rest_z - pivot_z = 10.5 - 3.5
cam_lens_y  = 7.5;   // holder: lens centre from the PCB centre, away from the header
module cam_frame() translate([x_cam, 0, cam_z]) rotate([0, 90 + cam_tilt, 0]) translate([-cam_lens_y, 0, cam_pcb_off - cam_plate_t - 4]) children();

// steering: both knuckles turn by `steer` about their kingpins (parallel steer, close enough for clearances)
function rotz(v, a) = [v[0] * cos(a) - v[1] * sin(a), v[0] * sin(a) + v[1] * cos(a)];
function kp(s) = [x_f, s * y_kp];
function arm_tip(s) = kp(s) + rotz([-arm * cos(ack), -s * arm * sin(ack)], steer);
link_tip  = kp(1) + rotz([0, y_link - y_kp], steer);
horn_ang  = -asin((link_tip[0] - x_f) / r_horn);
horn_tip  = [x_servo, y_servo] + rotz([0, r_horn], horn_ang);
module at_kingpin(s) translate([kp(s)[0], kp(s)[1], 0]) rotate(steer) translate(-[kp(s)[0], kp(s)[1], 0]) children();

// rear axle group
module p_base() color("#2f5d8a") base();
module p_rear_wheels() for (s = [-1, 1]) translate([x_r, s * track_r / 2, D_r / 2]) tyre_wheel(D_r, 14.7, 3, 3);
module p_axle() color("Silver") translate([x_r, 0, D_r / 2]) rotate([90, 0, 0]) cylinder(d = 4, h = track_r + 16, center = true);
module p_spur() translate([x_r, y_spur, D_r / 2]) spur();
module p_motor() {
    color("Firebrick") translate([mx, y_spur - 6.5, mz]) rotate([90, 0, 0]) cylinder(d = 20, h = 30);
    color("Goldenrod") translate([mx, y_spur - 6.5, mz]) rotate([-90, 0, 0]) cylinder(d = 1.5, h = 9);     // shaft
    color("Goldenrod") translate([mx, y_spur - 2, mz]) rotate([-90, 0, 0]) cylinder(d = 5, h = 4);        // pinion
}
// rear pod: one printed piece, a plate on the right-hand cells that wraps round the front of the spur
// to the left tower, both bearing towers, and the motor plate
module pod_plate_2d() difference() {
    union() {
        hull() for (c = pod_cells) translate(c) circle(r = R(cell_face + wall_face - 0.4), $fn = 6);
        translate([x_r - 9, -37]) square([18, 12]);                    // right tower foot
        translate([x_r - 9, 25]) square([18, 12]);                     // left tower foot
        translate([x_r + 9, 25]) square([mx - x_r + 2, 12]);           // round the front of the spur
        translate([x_r + 14, -8]) square([10, 45]);                    // strip in front of the spur
    }
    translate(spur_keep[0]) square(spur_keep[1] - spur_keep[0]);
}
module p_pod() {
    for (c = pod_cells) assert(cell_whole(c), str("pod on a cell that isn't whole: ", c));
    flange(pod_cells);
    color("Orange") translate([0, 0, ptop + standoff]) linear_extrude(3) pod_plate_2d();
    for (y = [-34, 34]) color("Orange") translate([x_r, y, 0]) difference() {
        hull() { translate([-9, -3, ptop + standoff]) cube([18, 6, 1]); translate([0, 3, D_r / 2]) rotate([90, 0, 0]) cylinder(d = 16, h = 6); }
        translate([0, 4, D_r / 2]) rotate([90, 0, 0]) cylinder(d = 9, h = 8);
        translate([0, 4, ptop + 9]) rotate([90, 0, 0]) linear_extrude(8) hex_windows([14, 8], 3.5, 1.2);
    }
    // motor plate: motor face on its inner side, pinion on the outer side
    color("Orange") translate([0, y_spur - 6.5, 0]) difference() {
        hull() { translate([x_r + 3, 0, ptop + standoff]) cube([mx - x_r + 6, 3, 1]); translate([mx, 0, mz]) rotate([-90, 0, 0]) cylinder(d = 22, h = 3); }
        translate([mx, -1, mz]) rotate([-90, 0, 0]) cylinder(d = 8, h = 6);
    }
}
// front: beam with kingpin bores, knuckles, wheels, tie rod
module p_beam() {
    flange(beam_cells);
    color("Orange") translate([x_f, 0, ptop + standoff + 3]) difference() {
        hull() for (s = [-1, 1]) translate([0, s * y_kp, 0]) cylinder(d = 10, h = 4);
        translate([0, 0, -1]) linear_extrude(6) hex_windows([10, 2 * y_kp - 14], 4, 1.2);
        for (s = [-1, 1]) translate([0, s * y_kp, -1]) cylinder(d = 3.4, h = 6);              // M3 kingpin screw
    }
}
// knuckle: yoke round the beam end (ears above and below), outboard spine, stub axle, Ackermann arm
z_beam = ptop + standoff + 3;                       // beam underside
module p_knuckle(s) at_kingpin(s) color("Gold") difference() {
    union() {
        translate([x_f, s * y_kp, z_beam - 4.5]) cylinder(d = 9, h = 4);                       // lower ear
        translate([x_f, s * y_kp, z_beam + 4.5]) cylinder(d = 9, h = 3);                       // upper ear
        translate([x_f - 3, s * (y_kp + 5.5) - (s > 0 ? 0 : 3), z_beam - 4.5]) cube([6, 3, 12]);   // spine, clear of the beam boss
        translate([x_f, s * (y_kp + 8.5), D_f / 2]) rotate([-s * 90, 0, 0]) cylinder(d = 4, h = track_f / 2 + 4 - y_kp - 8.5);   // stub axle
        hull() { translate([x_f, s * y_kp, z_beam + 6]) cylinder(d = 7, h = 3); translate([x_f - arm * cos(ack), s * (y_kp - arm * sin(ack)), z_beam + 6]) cylinder(d = 6, h = 3); }   // Ackermann arm, above the PCB
        if (s > 0) {   // drag-link arm, pointing inward, level with the servo horn
            translate([x_f, y_kp, z_beam + 7.5]) cylinder(d = 7, h = z_link - z_beam - 7.5);
            hull() { translate([x_f, y_kp, z_link]) cylinder(d = 7, h = 2.5); translate([x_f, y_link, z_link]) cylinder(d = 6, h = 2.5); }
        }
    }
    translate([x_f, s * y_kp, z_beam - 5]) cylinder(d = 3.2, h = 20);                         // kingpin screw
}
module p_knuckles() for (s = [-1, 1]) p_knuckle(s);
module p_front_wheels() for (s = [-1, 1]) at_kingpin(s) translate([x_f, s * track_f / 2, D_f / 2]) tyre_wheel(D_f, 8, 2, 2);   // two 2 mm O-rings
module p_tie_rod() color("Silver") hull() for (s = [-1, 1]) translate([arm_tip(s)[0], arm_tip(s)[1], z_beam + 9 + 1.5]) sphere(d = 3, $fn = 12);
// servo, its tower, horn and drag link
module p_servo() color("#151515") {
    translate([srv_x0, srv_y0, srv_z0]) cube([40, 20, 40.5]);
    translate([srv_x0 - 7, srv_y0, srv_z0 + 40.5 - 12.5 - 2.5]) cube([54, 20, 2.5]);          // tabs
    translate([x_servo, y_servo, z_link + 2]) cylinder(d = 6, h = 2);                           // output spline
}
module p_servo_tower() {
    flange(servo_cells);
    for (x = [srv_x0 - 9, srv_x0 + 41]) color("Orange") translate([x, srv_y0, ptop + standoff + 3]) difference() {
        cube([8, 20, srv_z0 + 40.5 - 12.5 - 2.5 - ptop - standoff - 3]);
        translate([-1, 10, 22]) rotate([90, 0, 90]) linear_extrude(10) hex_windows([16, 30], 4, 1.2);
    }
}
module p_horn() color("Silver") hull() { translate([x_servo, y_servo, z_link]) cylinder(d = 6, h = 2); translate([horn_tip[0], horn_tip[1], z_link]) cylinder(d = 4, h = 2); }
module p_drag_link() color("Silver") hull() { translate([horn_tip[0], horn_tip[1], z_link - 1.5]) sphere(d = 3, $fn = 12); translate([link_tip[0], link_tip[1], z_link - 1.5]) sphere(d = 3, $fn = 12); }
// camera: one fixed printed piece, PCB screwed straight on (bench holder stays on the desk)
module p_cam_piece() {   // printed as one piece with the beam
    color("Orange") cam_frame() difference() {
        translate([-pcb / 2 - 1, -pcb / 2 - 1, 0]) cube([pcb + 2, pcb + 2, cam_plate_t]);
        for (y = [-14, 14]) translate([14, y, -1]) cylinder(d = 2.8, h = 5);       // mounting holes (+X = away from the header)
        translate([-pcb / 2 - 2, -15, -1]) cube([12, 30, 5]);                       // header notch
        translate([4, 0, -1]) linear_extrude(5) hex_windows([14, 20], 4, 1.2);
    }
    color("Orange") cam_frame() for (y = [-14, 14]) translate([14, y, cam_plate_t]) difference() { cylinder(d = 5.5, h = 4); cylinder(d = 2.8, h = 5); }
    for (s = [-1, 1]) color("Orange") difference() {      // two cheeks from the flange to the plate edges
        hull() {
            translate([x_f - 5, s * (pcb / 2 + 1 + cheek_t / 2) - cheek_t / 2, z_beam + 4]) cube([10, cheek_t, 1]);
            cam_frame() translate([-pcb / 2 - 1, s > 0 ? pcb / 2 + 1 : -pcb / 2 - 1 - cheek_t, 0]) cube([pcb + 2, cheek_t, cam_plate_t]);   // beside the plate, clear of the camera PCB
        }
        translate([84, s * (pcb / 2 + 1) + 5, 34]) rotate([90, 0, 0]) linear_extrude(10) hex_windows([22, 26], 5, 1.4);
    }
}
module p_camera() {
    color("MidnightBlue", 0.8) cam_frame() translate([-pcb / 2, -pcb / 2, cam_plate_t + 4]) cube([pcb, pcb, 1.6]);
    color("#111") cam_frame() translate([cam_lens_y - 7, -7, cam_plate_t + 5.6]) cube([14, 14, 12]);   // lens holder
}
// robot PCB (not designed yet) flat against the base, in front of the servo, under the tie rod
module p_pcb_posts() for (c = pcb_cells) { flange([c], 3); color("Silver") translate([c[0], c[1], ptop + standoff + 3]) cylinder(d = 5.5, h = 3, $fn = 6); }
module p_pcb() {
    color("DarkGreen", 0.9) translate([pcb_ctr[0] - pcb_size[0] / 2, pcb_ctr[1] - pcb_size[1] / 2, pcb_z]) difference() {
        cube([pcb_size[0], pcb_size[1], 1.6]);
        for (c = pcb_cells) translate([c[0] - pcb_ctr[0] + pcb_size[0] / 2, c[1] - pcb_ctr[1] + pcb_size[1] / 2, -1]) cylinder(d = 3.2, h = 4);
    }
    color("#0b3d91") translate([pcb_ctr[0] - pcb_size[0] / 2 + 3, -30.5, pcb_z + 1.6 + 2]) cube([18, 61, 1.6]);   // Teensy 4.1 across, USB to the side
    color("#0b3d91") translate([pcb_ctr[0] - pcb_size[0] / 2 + 3, -30.5, pcb_z + 1.6]) cube([18, 61, 2]);       // its headers/socket (block)
}
// battery behind the rear axle, across the car, on a cradle off the bearing towers, ballast pocket under it
module p_cradle() {
    color("Orange") translate([bat_x1 - bat[0] - 4, -bat[1] / 2 - 3, bat_z0 - 6]) difference() {
        cube([bat[0] + 4, bat[1] + 6, 6]);
        translate([1.5, 2.5, 3]) cube([bat[0] + 1, bat[1] + 1, 4]);                              // battery seat, 0.5 mm clearance
        translate([(bat[0] + 4) / 2 - 8, (bat[1] + 6) / 2 - 15, -1]) cube([16, 30, 3.5]);         // ballast pocket, open below
        for (x = [6, bat[0] - 6], y = [1, bat[1] + 2]) translate([x, y, -1]) cube([6, 3, 8]);    // strap slots
    }
    for (y = [-34, 34]) color("Orange") hull() {                                                  // arms back from the towers
        translate([x_r - 4, y - 3, D_r / 2 + 4]) cube([4, 6, bat_z0 - D_r / 2 - 4]);   // grows out of the tower
        translate([bat_x1 - bat[0] - 4, y > 0 ? bat[1] / 2 + 1 : -bat[1] / 2 - 4, bat_z0 - 6]) cube([bat[0] + 4, 3, 6]);   // along the cradle wall, outside the seat
    }
}
module p_ballast() color("DimGray") translate([bat_x1 - bat[0] / 2 - 2 - 8, -15, bat_z0 - 6 - 0.5]) cube([16, 30, 3]);
module p_battery() color("MediumPurple") translate([bat_x1 - bat[0] - 1, -bat[1] / 2 + 1, bat_z0 - 3 + 1]) minkowski() { cube([bat[0] - 2, bat[1] - 2, bat[2] - 2]); sphere(1, $fn = 12); }

parts = ["base", "rear_wheels", "axle", "spur", "motor", "pod", "beam", "knuckles", "front_wheels",
         "tie_rod", "servo", "servo_tower", "horn", "drag_link", "cam_piece", "camera", "pcb_posts", "pcb", "cradle", "ballast", "battery"];
module show(n) {
    if (n == "base") p_base();               if (n == "rear_wheels") p_rear_wheels(); if (n == "axle") p_axle();
    if (n == "spur") p_spur();               if (n == "motor") p_motor();             if (n == "pod") p_pod();
    if (n == "beam") p_beam();               if (n == "knuckles") p_knuckles();
    if (n == "front_wheels") p_front_wheels(); if (n == "tie_rod") p_tie_rod();       if (n == "servo") p_servo();
    if (n == "servo_tower") p_servo_tower(); if (n == "horn") p_horn();               if (n == "drag_link") p_drag_link();
    if (n == "cam_piece") p_cam_piece();     if (n == "camera") p_camera();           if (n == "pcb_posts") p_pcb_posts();
    if (n == "pcb") p_pcb();                 if (n == "cradle") p_cradle();           if (n == "ballast") p_ballast();
    if (n == "battery") p_battery();
}
if (part == "all") for (n = parts) show(n); else show(part);
