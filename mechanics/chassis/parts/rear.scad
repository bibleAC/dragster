// Rear end: wheels, axle, spur, motor, and the rear pod (towers + motor plate, printed with the battery cradle).
// Included by ../layout.scad (uses its settings); not meant to be opened on its own.

// rear wheels: hub extension on the inner side, ending in a small lip that runs on the bearing's inner race
module p_rear_wheels() for (s = [-1, 1]) translate([x_r, s * track_r / 2, D_r / 2]) {
    cast_wheel(D_r, w_r, tyre_t, axle_d);
    color("Gainsboro") rotate([s * 90, 0, 0]) difference() {
        union() {
            translate([0, 0, w_r / 2]) cylinder(d = 15, h = hub_ext_r - 1);
            translate([0, 0, w_r / 2 + hub_ext_r - 1.01]) cylinder(d = rear_bearing[0] + 2, h = 1.01);
        }
        translate([0, 0, w_r / 2 - 1]) cylinder(d = axle_d, h = hub_ext_r + 2);
    }
}
module p_axle() color("Silver") translate([x_r, 0, D_r / 2]) rotate([90, 0, 0]) cylinder(d = axle_d, h = track_r + w_r, center = true);
module p_spur() translate([x_r, y_spur, D_r / 2]) spur(z_spur, gear_m, 5, axle_d);
module p_motor() {
    color("Firebrick") translate([mx, y_spur - 6.5, mz]) rotate([90, 0, 0]) cylinder(d = 20, h = 30);
    color("Goldenrod") translate([mx, y_spur - 6.5, mz]) rotate([-90, 0, 0]) cylinder(d = 1.5, h = 9);    // shaft
    color("Goldenrod") translate([mx, y_spur - 2, mz]) rotate([-90, 0, 0]) cylinder(d = 7.5, h = 4);     // 15T pinion
}
// pod plate: the pod's cells, both tower feet, and a strip round the front of the spur joining them
tower_foot = [18, 12];
module pod_plate_2d() difference() {
    union() {
        hull() for (c = pod_cells) translate(c) circle(d = boss_d + 2);
        for (s = [-1, 1]) translate([x_r - tower_foot[0] / 2, s > 0 ? y_tower + tower_t / 2 - tower_foot[1] : -y_tower - tower_t / 2]) square(tower_foot);
        translate([x_r + 9, y_tower + tower_t / 2 - tower_foot[1]]) square([15.3, tower_foot[1]]);   // round the front of the spur
        translate([x_r + 18.7, -8]) square([5.6, y_tower + tower_t / 2 + 8]);                       // strip in front of the spur
    }
    translate(spur_keep[0]) square(spur_keep[1] - spur_keep[0]);
}
// tower side profile (x, z), for its hex windows
tower_pts = concat([for (x = [-9, 9]) [x, ftop]], [for (a = [0 : 30 : 359]) [8 * cos(a), D_r / 2 + 8 * sin(a)]]);
module p_tower(s) color("Orange") translate([x_r, s * y_tower, 0]) difference() {
    hull() {
        translate([-9, -tower_t / 2, ptop]) cube([18, tower_t, foot_t]);
        translate([0, tower_t / 2, D_r / 2]) rotate([90, 0, 0]) cylinder(d = 16, h = tower_t);
    }
    translate([0, tower_t, D_r / 2]) rotate([90, 0, 0]) cylinder(d = axle_d + 1, h = 2 * tower_t);                  // axle passes
    translate([0, s > 0 ? tower_t / 2 - rear_bearing[2] + 0.01 : -tower_t / 2 - 0.01, D_r / 2])   // bearing seat, from the outer face
        rotate([-90, 0, 0]) cylinder(d = rear_bearing[1] + 2 * bearing_clearance, h = rear_bearing[2]);
    translate([0, tower_t, 0]) rotate([90, 0, 0]) linear_extrude(2 * tower_t)
        hex_windows_in(tower_pts, 3.5, 1.2, 1.2, [[0, D_r / 2], [0, ptop]], rear_bearing[1] / 2);
}
module p_pod() {
    flange(pod_cells);
    color("Orange") translate([0, 0, ptop]) linear_extrude(foot_t) difference() {
        pod_plate_2d();
        for (c = pod_cells) translate(c) circle(d = m3_clear, $fn = 24);
    }
    for (s = [-1, 1]) p_tower(s);
    // motor plate: motor face on its inner side, pinion on the outer side; slotted screws set the mesh
    dir = [cos(mang), sin(mang)];
    color("Orange") translate([0, y_spur - 6.5, 0]) difference() {
        hull() { translate([x_r + 3, 0, ptop]) cube([mx - x_r + 6, 3, 1]); translate([mx, 0, mz]) rotate([-90, 0, 0]) cylinder(d = 22, h = 3); }
        translate([mx, -1, mz]) rotate([-90, 0, 0]) cylinder(d = 8 + 2 * mesh_adj, h = 6);                         // motor boss
        for (k = [-1, 1]) let(c = [mx, mz] + k * motor_holes / 2 * [-dir[1], dir[0]])
            hull() for (e = [-1, 1]) translate([c[0] + e * mesh_adj / 2 * dir[0], -1, c[1] + e * mesh_adj / 2 * dir[1]])
                rotate([-90, 0, 0]) cylinder(d = motor_screw, h = 6, $fn = 16);
    }
}
