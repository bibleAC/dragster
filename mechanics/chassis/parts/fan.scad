// Suction fan: skirt (printed with the base), fan, its mount, fan ESC.
// Included by ../layout.scad (uses its settings); not meant to be opened on its own.

// skirt wall; where it runs under the base's deep rim it stops at the rim's underside
module p_skirt() color("DimGray") difference() {
    translate([0, 0, skirt_gap]) linear_extrude(pz0 - skirt_gap + 0.01) difference() { skirt_2d(); offset(delta = -skirt_t) skirt_2d(); }
    translate([0, 0, pz0 + plate_t - max(rim_h, plate_t)]) linear_extrude(20) difference() { outline(); outline(rim_w); }
}
module p_fan() {
    color("SteelBlue") translate([fan_pos[0], fan_pos[1], ptop]) difference() { cylinder(d = fan_d, h = fan_h); translate([0, 0, -1]) cylinder(d = fan_d - 2, h = fan_h + 2); }
    color("#333") translate([fan_pos[0], fan_pos[1], ptop + fan_h / 2 - 6]) cylinder(d = 12, h = 12);   // motor
}
// mount: a sleeve round the fan's foot on three screw pads; the fan stands on the base over its inlet
sleeve = [fan_d + 0.3, 1.6, 10];   // inside, wall, height
module p_fan_mount() {
    color("Orange") translate([fan_pos[0], fan_pos[1], 0]) difference() {
        union() {
            translate([0, 0, ptop]) cylinder(d = sleeve[0] + 2 * sleeve[1], h = sleeve[2]);
            translate([0, 0, ptop]) linear_extrude(foot_t) for (c = fan_cells) hull() {
                translate(c - fan_pos) circle(d = boss_d + 2);
                rotate(atan2(c[1] - fan_pos[1], c[0] - fan_pos[0])) translate([sleeve[0] / 2, -5]) square([1, 10]);
            }
        }
        translate([0, 0, ptop - 1]) cylinder(d = sleeve[0], h = sleeve[2] + 2, $fn = 96);
        for (c = fan_cells) translate([c[0] - fan_pos[0], c[1] - fan_pos[1], ptop - 1]) cylinder(d = m3_clear, h = foot_t + 2, $fn = 24);
    }
    for (c = fan_cells) screw_head(c, ftop);
}
module p_fan_esc() color("#0b3d91") translate([esc_pos[0], esc_pos[1], ptop]) cube(fan_esc);   // taped down
