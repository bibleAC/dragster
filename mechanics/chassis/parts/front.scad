// Front end: beam with the camera piece (one print: part print_front), knuckles, wheels, tie rod, camera.
// Included by ../layout.scad (uses its settings); not meant to be opened on its own.

// beam: kingpin bosses at the ends, sits on its foot; the three middle screws are reached through the beam
module p_beam() {
    flange(beam_cells);
    beam_pts = rect_pts([10, 2 * y_kp - 10]);                                        // plan outline between the bosses
    under = [for (m = beam_cells) if (abs(m[0] - x_f) < 6) [m[0] - x_f, m[1]]];        // screws under the beam body
    color("Orange") translate([x_f, 0, z_beam]) difference() {
        hull() for (s = [-1, 1]) translate([0, s * y_kp, 0]) cylinder(d = 10, h = beam_h);
        translate([0, 0, -1]) linear_extrude(beam_h + 2) hex_windows_in(beam_pts, 4, 1.2, 1.2, [for (m = beam_cells) [m[0] - x_f, m[1]]], boss_d / 2 + 1);
        for (s = [-1, 1]) translate([0, s * y_kp, -1]) cylinder(d = m3_clear, h = beam_h + 2);   // M3 kingpin
        for (m = under) translate([m[0], m[1], -1]) cylinder(d = head_d + 1, h = beam_h + 2);      // room for the screw head
    }
}
// knuckle: yoke round the beam end (ears above and below), outboard spine, Ackermann arm.
// The wheel's axle is an M3 screw into an insert in the stub; a lip clamps only the inner race of the bearing.
stub_y0 = y_kp + 5.5;                          // spine inner face
wheel_in = track_f / 2 - w_f / 2;              // wheel inner face
module p_knuckle(s) at_kingpin(s) color("Gold") difference() {
    union() {
        for (e = [[z_beam - 4.5, 4], [z_beam + beam_h + 0.5, 3]]) hull() {                             // lower and upper ear, joined to the spine
            translate([x_f, s * y_kp, e[0]]) cylinder(d = 9, h = e[1]);
            translate([x_f - 4, s > 0 ? stub_y0 : -stub_y0 - 3, e[0]]) cube([8, 3, e[1]]);
        }
        translate([x_f - 4, s > 0 ? stub_y0 : -stub_y0 - 3, z_beam - 4.5]) cube([8, 3, beam_h + 8]);  // spine, clear of the beam boss
        translate([x_f, s * stub_y0, D_f / 2]) rotate([-s * 90, 0, 0]) {
            cylinder(d = 8, h = wheel_in - stub_y0 - 0.5);                                              // stub
            cylinder(d = front_bearing[0] + 1.5, h = wheel_in - stub_y0);                               // lip on the inner race
        }
        hull() { translate([x_f, s * y_kp, z_beam + 6]) cylinder(d = 7, h = 3);
                 translate([arm_tip(s)[0], arm_tip(s)[1], z_beam + 6]) cylinder(d = 6, h = 3); }          // Ackermann arm
        if (s > 0) {   // drag-link arm, up to the horn height and in to the link line
            translate([x_f, y_kp, z_beam + 7.5]) cylinder(d = 10, h = z_link - z_beam - 7.5);
            hull() { translate([x_f, y_kp, z_link]) cylinder(d = 10, h = 2.5); translate([x_f, y_link, z_link]) cylinder(d = 6, h = 2.5); }
        }
    }
    translate([x_f, s * y_kp, z_beam - 5]) cylinder(d = m3_clear, h = 40);                                // kingpin: M3 x 20 + nyloc underneath
    if (s > 0) translate([x_f, y_kp, z_beam + 9]) cylinder(d = head_d + 1, h = 40);                         // head sits on the arm, reached down the column
    translate([x_f, s * wheel_in, D_f / 2]) rotate([s * 90, 0, 0]) translate([0, 0, -0.01]) cylinder(d = insert_d, h = insert_l + 1, $fn = 24);   // axle insert
    translate([arm_tip(s)[0], arm_tip(s)[1], z_beam + 5]) cylinder(d = link_pin, h = 5, $fn = 16);                       // tie-rod ball link
    if (s > 0) translate([x_f, y_link, z_link - 1]) cylinder(d = link_pin, h = 5, $fn = 16);                             // drag-link ball link
}
module p_knuckles() for (s = [-1, 1]) p_knuckle(s);
// front wheels: two 683ZZ bearings in the hub (see test_wheel.scad), M3 screw axle
module p_front_wheels() for (s = [-1, 1]) at_kingpin(s) translate([x_f, s * track_f / 2, D_f / 2]) {
    cast_wheel(D_f, w_f, tyre_t, front_bearing[1]);
    color("Silver") rotate([90, 0, 0]) cylinder(d = front_bearing[1], h = w_f, center = true);          // bearings
    color("#222") rotate([-s * 90, 0, 0]) translate([0, 0, w_f / 2]) cylinder(d = head_d, h = 3);   // M3 axle screw head (and washer)
}
module p_tie_rod() color("Silver") hull() for (s = [-1, 1]) translate([arm_tip(s)[0], arm_tip(s)[1], z_beam + 10.5]) sphere(d = 3, $fn = 12);
// camera: one fixed printed piece, the camera PCB screwed straight on (the bench holder stays on the desk)
module p_cam_piece() {
    color("Orange") cam_frame() difference() {
        union() {
            translate([-pcb / 2 - 1, -pcb / 2 - 1, 0]) cube([pcb + 2, pcb + 2, cam_plate_t]);
            for (y = [-14, 14]) translate([14, y, 0]) cylinder(d = 5.5, h = cam_plate_t + 4);    // stand-offs for the camera PCB
        }
        for (y = [-14, 14]) translate([14, y, -1]) cylinder(d = 2.8, h = cam_plate_t + 6);     // camera PCB screws (+X = away from the header)
        translate([-pcb / 2 - 2, -15, -1]) cube([12, 30, 5]);                                  // header notch
        translate([4, 0, -1]) linear_extrude(5) hex_windows([14, 20], 4, 1.2, 1.2);
    }
    // two cheeks: side outline (x, z) = a foot on the beam flange (ahead of the drag-link arm's sweep) hulled with the plate's edge
    cheek_pts = concat([[x_f + 16, z_beam], [x_f + 24, z_beam], [x_f + 16, z_beam + 1], [x_f + 24, z_beam + 1]],
                       [for (x = [-pcb / 2 - 1, pcb / 2 + 1], z = [0, cam_plate_t]) cam_pt([x, 0, z])]);
    for (s = [-1, 1]) color("Orange") translate([0, s > 0 ? pcb / 2 + 1 + cheek_t : -pcb / 2 - 0.95, 0]) rotate([90, 0, 0])
        linear_extrude(cheek_t + 0.05) difference() { hull_of(cheek_pts); hex_windows_in(cheek_pts, 5, 1.4, 2); }   // 0.05 into the plate so they fuse
}
module p_camera() {
    color("MidnightBlue", 0.8) cam_frame() translate([-pcb / 2, -pcb / 2, cam_plate_t + 4]) cube([pcb, pcb, 1.6]);
    color("#111") cam_frame() translate([cam_lens_y - 7, -7, cam_plate_t + 5.6]) cube([14, 14, 12]);   // lens holder
}
