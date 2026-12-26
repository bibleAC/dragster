// Servo, servo tower, horn and drag link.
// Included by ../layout.scad (uses its settings); not meant to be opened on its own.

// DS3218, upside down: output face at the bottom, tabs servo_tab_height above it
module p_servo() color("#151515") {
    translate([srv_x0, srv_y0, srv_z0]) cube(servo_case);
    difference() {
        translate([srv_cx - 27.25, srv_y0, srv_tab_z]) cube([54.5, servo_case[1], 2.5]);                  // tabs
        for (x = [-1, 1], y = [-1, 1]) translate([srv_cx + x * servo_tab_holes[0] / 2, y_servo + y * servo_tab_holes[1] / 2, srv_tab_z - 1]) cylinder(d = 3, h = 5);
    }
    translate([x_servo, y_servo, z_link + 2]) cylinder(d = 6, h = 2);                                        // output spline
    for (x = [-1, 1], y = [-1, 1]) if (!printing) color("#222")                                             // tab screws
        translate([srv_cx + x * servo_tab_holes[0] / 2, y_servo + y * servo_tab_holes[1] / 2, srv_tab_z + 2.5]) cylinder(d = head_d, h = 3);
}
// tower: a foot plate on three screws, two legs under the servo's tabs (M3 self-tapping into the leg tops)
leg_w = 8;
leg_x = [for (k = [-1, 1]) srv_cx + k * servo_tab_holes[0] / 2];
leg_h = srv_tab_z - ftop;
module p_servo_tower() {
    for (c = servo_cells) flange([c]);
    color("Orange") translate([0, 0, ptop]) linear_extrude(foot_t) difference() {      // foot plate joining the pads and legs
        union() {
            hull() { translate(servo_cells[0]) circle(d = boss_d + 2); translate([leg_x[0] - leg_w / 2, srv_y0]) square([leg_w, servo_case[1] - 2]); }
            hull() { for (c = [servo_cells[1], servo_cells[2]]) translate(c) circle(d = boss_d + 2);
                     for (x = leg_x) translate([x - leg_w / 2, srv_y0]) square([leg_w, servo_case[1] - 2]); }
        }
        for (c = servo_cells) translate(c) circle(d = head_d + 1);                         // room for the screw heads
        translate(fan_pos) circle(d = fan_d + 2 * 1.6 + 3);                               // clear of the fan mount
    }
    // front leg: with link_side = out it is 2 mm narrower so the drag link passes outside it; with in, the link
    // passes through a window in its inner half and the outer part keeps the leg in one piece
    for (x = leg_x) color("Orange") translate([x - leg_w / 2, srv_y0, ftop]) {
        wide = (x > x_servo && hd > 0) ? servo_case[1] - 2 : servo_case[1];
        win  = [-1, -1, z_link - 6 - ftop];
        difference() {
            cube([leg_w, wide, leg_h]);
            translate([-1, 0, 0]) rotate([90, 0, 90]) linear_extrude(leg_w + 2)
                hex_windows_in(rect_pts([wide, leg_h - 14], [wide / 2, (leg_h - 14) / 2 + 2]), 4, 1.2, 1.5);
            if (x > x_servo && hd < 0) translate(win) cube([leg_w + 2, 15, 9]);                                   // drag-link window
            for (y = [-1, 1]) translate([leg_w / 2, y_servo - srv_y0 + y * servo_tab_holes[1] / 2, leg_h - 10]) cylinder(d = 2.5, h = 11, $fn = 16);   // tab screws
        }
    }
}
module p_horn() color("Silver") difference() {
    hull() { translate([x_servo, y_servo, z_link]) cylinder(d = 6, h = 2); translate([horn_tip[0], horn_tip[1], z_link]) cylinder(d = 4, h = 2); }
    translate([horn_tip[0], horn_tip[1], z_link - 1]) cylinder(d = link_pin, h = 4, $fn = 16);
}
module p_drag_link() color("Silver") hull() { translate([horn_tip[0], horn_tip[1], z_link - 1.5]) sphere(d = 3, $fn = 12); translate([link_tip[0], link_tip[1], z_link - 1.5]) sphere(d = 3, $fn = 12); }
