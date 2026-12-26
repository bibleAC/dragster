// Robot PCB (placeholder until it is designed) on printed spacers: M3 from the top, through the PCB and spacer into the base.
// Included by ../layout.scad (uses its settings); not meant to be opened on its own.

module p_pcb_spacers() for (c = pcb_cells) color("Orange") translate([c[0], c[1], ptop]) difference() {
    cylinder(d = 7, h = pcb_lift);
    translate([0, 0, -1]) cylinder(d = m3_clear, h = pcb_lift + 2, $fn = 24);
}
module p_pcb() {
    color("DarkGreen", 0.9) translate([pcb_ctr[0] - pcb_size[0] / 2, pcb_ctr[1] - pcb_size[1] / 2, pcb_z]) difference() {
        cube([pcb_size[0], pcb_size[1], 1.6]);
        for (c = pcb_cells) translate([c[0] - pcb_ctr[0] + pcb_size[0] / 2, c[1] - pcb_ctr[1] + pcb_size[1] / 2, -1]) cylinder(d = 3.2, h = 4);
    }
    color("#0b3d91") translate([pcb_ctr[0] - pcb_size[0] / 2 + 3, -30.5, pcb_z + 1.6]) cube([18, 61, 3.6]);   // Teensy 4.1 on its socket, USB to the side
    for (c = pcb_cells) screw_head(c, pcb_z + 1.6);
}
