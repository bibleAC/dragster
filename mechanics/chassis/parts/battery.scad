// Battery, its cradle (printed with the rear pod: part print_pod) and the ballast plate.
// Included by ../layout.scad (uses its settings); not meant to be opened on its own.

// battery behind the rear axle, across the car, on a cradle off the bearing towers, ballast pocket under it
module p_cradle() {
    color("Orange") translate([bat_x1 - bat[0] - 4, -bat[1] / 2 - 3, bat_z0 - 6]) difference() {
        cube([bat[0] + 4, bat[1] + 6, 6]);
        translate([1.5, 2.5, 3]) cube([bat[0] + 1, bat[1] + 1, 4]);                              // battery seat, 0.5 mm clearance
        translate([(bat[0] + 4) / 2 - 8, (bat[1] + 6) / 2 - 15, -1]) cube([16, 30, 3.5]);         // ballast pocket, open below
        for (x = [6, bat[0] - 6], y = [1, bat[1] + 2]) translate([x, y, -1]) cube([6, 3, 8]);    // strap slots
        // floor windows in two strips beside the ballast pocket, clear of the strap slots
        for (y = [4.5, bat[1] + 6 - 4.5 - 12]) translate([0, 0, -1]) linear_extrude(4)
            hex_windows_in(rect_pts([bat[0] + 4 - 3, 12], [(bat[0] + 4) / 2, y + 6]), 4, 1.2, 0.3);
    }
    // arms back from the towers; side profile (x, z) for their windows
    arm_pts = [[x_r - 4, D_r / 2 + 4], [x_r, D_r / 2 + 4], [x_r, bat_z0], [bat_x1 - bat[0] - 4, bat_z0], [bat_x1 - bat[0] - 4, bat_z0 - 6], [bat_x1, bat_z0 - 6]];
    for (s = [-1, 1]) color("Orange") difference() {
        hull() {
            translate([x_r - 4, s * y_tower - tower_t / 2, D_r / 2 + 4]) cube([4, tower_t, bat_z0 - D_r / 2 - 4]);
            translate([bat_x1 - bat[0] - 4, s > 0 ? bat[1] / 2 + 1 : -bat[1] / 2 - 4, bat_z0 - 6]) cube([bat[0] + 4, 3, 6]);
        }
        translate([0, s * 50, 0]) rotate([90, 0, 0]) linear_extrude(100, center = true) hex_windows_in(arm_pts, 4, 1.2, 1.5);
    }
}
module p_ballast() color("DimGray") translate([bat_x1 - bat[0] / 2 - 2 - 8, -15, bat_z0 - 6 - 0.5]) cube([16, 30, 3]);
module p_battery() color("MediumPurple") translate([bat_x1 - bat[0] - 1, -bat[1] / 2 + 1, bat_z0 - 3 + 1])
    minkowski() { cube([bat[0] - 2, bat[1] - 2, bat[2] - 2]); sphere(1, $fn = 12); }
