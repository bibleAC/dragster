// Honeycomb base: cell grid, outline, sealed area under the skirt, the base itself.
// Included by ../layout.scad (uses its settings); not meant to be opened on its own.

function R(f) = f / sqrt(3);
function cell_pos(i, j) = [i * col_dx, j * pitch + (i % 2 == 0 ? 0 : pitch / 2)];
function near_cell(x, y) = let(i = round(x / col_dx)) cell_pos(i, round((y - (i % 2 == 0 ? 0 : pitch / 2)) / pitch));

module outline(inset = 0)
    offset(r = -inset) offset(r = corner_r) offset(r = -2*corner_r) offset(r = corner_r) polygon(outline_pts);
function seg_dist(p, a, b) = let(ab = b - a, t = max(0, min(1, ((p - a) * ab) / (ab * ab)))) norm(p - (a + t * ab));
function inside(p, pts) = let(n = len(pts), hits = [for (i = [0 : n - 1]) let(a = pts[i], b = pts[(i + 1) % n])
    if ((a[1] > p[1]) != (b[1] > p[1]) && p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) 1]) len(hits) % 2 == 1;
function outline_sd(p, inset) = let(n = len(outline_pts),
    d = min([for (i = [0 : n - 1]) seg_dist(p, outline_pts[i], outline_pts[(i + 1) % n])])) (inside(p, outline_pts) ? -d : d) + inset;
function cell_keep(c) = cell_face/2 - outline_sd(c, rim_w) >= min_open;
// skirt area in 2D (rectangle minus the step round the spur notch)
module skirt_2d() difference() {
    translate([skirt_cx - skirt_l / 2, -skirt_w / 2]) square([skirt_l, skirt_w]);
    translate([-200, skirt_notch[0][1]]) square([skirt_notch[0][0] + 200, 200]);   // notch runs out to the side: no thin finger of skirt beside it
}
// the hexagon lightening pattern, minus a solid boss round every mount
module hexes_2d() difference() {
    intersection() {
        outline(rim_w);
        union() for (i = [-10 : 10], j = [-4 : 4]) let(c = cell_pos(i, j)) if (cell_keep(c)) translate(c) circle(r = R(cell_face), $fn = 6);
    }
    for (m = mounts) translate(m) circle(d = max(boss_d, cell_face + 2 * wall_face));   // big enough to join the walls
}
// Honeycomb base. Outside the skirt the hexagons go right through; inside it they are pockets from the top
// with floor_t left at the bottom, so the suction area stays sealed; under the skirt wall the plate is solid.
module base() {   // print upside down, top face on the bed
    for (m = mounts) assert(outline_sd(m, rim_w) <= -boss_d / 2, str("mount too close to the edge: ", m));
    wall_band = skirt_t + 2;
    boss_h = max(plate_t, insert_l + 0.5);
    translate([0, 0, pz0]) difference() {
        union() {
            linear_extrude(plate_t) outline();
            translate([0, 0, plate_t - max(rim_h, plate_t)]) linear_extrude(max(rim_h, plate_t)) difference() { outline(); outline(rim_w); }   // deep rim
            for (m = mounts) translate([m[0], m[1], plate_t - boss_h]) cylinder(d = boss_d, h = boss_h);                 // insert bosses
        }
        translate([0, 0, -1]) linear_extrude(plate_t + 2) difference() { hexes_2d(); offset(delta = wall_band) skirt_2d(); }
        translate([0, 0, floor_t]) linear_extrude(plate_t) intersection() { hexes_2d(); offset(delta = -wall_band) skirt_2d(); }
        for (m = mounts) translate([m[0], m[1], plate_t - boss_h - 1]) cylinder(d = insert_d, h = boss_h + 2, $fn = 24);   // M3 heat-set inserts
        translate([fan_pos[0], fan_pos[1], -10]) cylinder(d = fan_d - 4, h = plate_t + 20);                // fan inlet
    }
}
