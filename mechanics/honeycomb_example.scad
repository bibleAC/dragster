// Honeycomb chassis base with tapered (hourglass) cells + screw clamp — standalone example
//
// Every cell is countersunk from both faces: wide at the faces (cell_face), narrow in the
// middle (cell_waist). A part has a tapered hex boss that seats in the top countersink, a
// "nut wedge" seats in the bottom one, and an M3 screw through the cell pulls them together,
// sandwiching the cell walls between the two tapers. The hex taper self-centres the part and
// stops it rotating. The base carries no other mounting features.
//
// All parameters live above the first function/module so the Customizer shows them
// (sliders for [min:step:max], dropdowns for [value:Label, ...]).
//
// Export: openscad -o base.stl  -D 'part="base"'  honeycomb_example.scad
//         openscad -o mount.stl -D 'part="mount"' honeycomb_example.scad
//         openscad -o wedge.stl -D 'part="wedge"' honeycomb_example.scad

/* [View] */
// Part to show or export
part       = "assembly";   // [base:Base, mount:Example top mount (print orientation), wedge:Nut wedge (print orientation), assembly:Base + clamps, section:Section through a clamped cell]
// Show the screws in assembly and section views
show_screw = true;

/* [Base] */
// Outline: a rounded rectangle from the sliders below, or your own polygon (custom_pts)
shape      = "rect";   // [rect:Rectangle (plate_l x plate_w), custom:Custom polygon (custom_pts)]
// Rectangle length (X, along the car)
plate_l    = 200;   // [80:5:300]
// Rectangle width (Y)
plate_w    = 80;    // [40:5:150]
// Custom outline: [x, y] points in order (either direction), centred on the origin, front = +X
custom_pts = [[-100, -40], [60, -40], [100, -15], [100, 15], [60, 40], [-100, 40]];
// Thickness: countersink + straight waist + countersink
plate_t    = 6;     // [4:0.5:12]
// Corner radius (rounds every corner of the outline, convex and concave)
corner_r   = 6;     // [0:0.5:15]
// Solid border around the honeycomb
rim_w      = 5;     // [2:0.5:10]
// Cells cut by the rim are kept only if at least this much of them is open (drops slivers)
min_open   = 3;     // [0.5:0.5:10]

/* [Cells] */
// Opening at the faces, across flats
cell_face  = 12;    // [6:0.5:20]
// Narrowest size, in the middle, across flats
cell_waist = 10;    // [5:0.5:18]
// Countersink depth on each face (keep the taper under 45° from vertical)
taper_h    = 2.5;   // [0.5:0.1:5]
// Wall at the faces, a multiple of your line width (thickest in the middle = wall_face + cell_face - cell_waist)
wall_face  = 1.6;   // [0.8:0.4:4]

/* [Clamp] */
// M3 clearance hole
m3_clear   = 3.4;   // [3:0.05:3.8]
// M3 nut across flats + clearance
nut_af     = 5.7;   // [5.4:0.05:6.2]
// M3 nut height + clearance
nut_h      = 2.6;   // [2.2:0.1:3.2]
// Radial clearance on the tapered bosses
fit_clr    = 0.1;   // [0:0.05:0.4]
// Flange gap to the face, so the clamp bears on the taper and not the face
standoff   = 0.3;   // [0:0.1:1]
// Cut this much off the boss tip, so it stays clear of the waist and the other boss
boss_trim  = 0.5;   // [0:0.1:2]
// Example top mount flange size
mount_w    = 20;    // [12:1:40]
// Example top mount flange thickness
mount_t    = 3;     // [1.5:0.5:6]
// Nut wedge thickness below the bottom face
wedge_base = 2.5;   // [1.5:0.5:5]

/* [Hidden] */
$fn    = 48;
pitch  = cell_waist + wall_face + (cell_face - cell_waist);
col_dx = pitch * sqrt(3) / 2;
assert(plate_t > 2*taper_h, "plate too thin for both countersinks");
assert(cell_waist > m3_clear + 2, "waist too small for the screw");
assert(boss_trim <= taper_h - 1, "boss_trim leaves less than 1 mm of taper");

function R(f) = f / sqrt(3);   // across flats -> circumradius (what $fn=6 shapes want)
function cell_pos(i, j) = [i * col_dx, j * pitch + (i % 2 == 0 ? 0 : pitch / 2)];

// One hourglass cell, vertex on +X like circle($fn=6). ext pokes past both faces.
module cell_shape(ext = 0)
    rotate_extrude($fn = 6) polygon([
        [0, -ext], [R(cell_face), -ext], [R(cell_face), 0], [R(cell_waist), taper_h],
        [R(cell_waist), plate_t - taper_h], [R(cell_face), plate_t],
        [R(cell_face), plate_t + ext], [0, plate_t + ext]]);

// Tapered hex boss that seats in the TOP countersink (z = plate_t - taper_h .. plate_t),
// plus a straight collar up to the standoff. Mirror it in z for the bottom.
// The tip is trimmed by boss_trim: only the slope clamps, the tip just has to stay clear.
module taper_boss()
    let(tip_f = cell_waist + (cell_face - cell_waist) * boss_trim / taper_h)
    rotate_extrude($fn = 6) polygon([
        [0, plate_t - taper_h + boss_trim], [R(tip_f - 2*fit_clr), plate_t - taper_h + boss_trim],
        [R(cell_face - 2*fit_clr), plate_t], [R(cell_face - 2*fit_clr), plate_t + standoff],
        [0, plate_t + standoff]]);

// ================= OUTLINE =================
// Everything below works from outline_pts, so any simple polygon (no self-crossings) works.
outline_pts = shape == "custom" ? custom_pts :
    [[-plate_l/2, -plate_w/2], [plate_l/2, -plate_w/2], [plate_l/2, plate_w/2], [-plate_l/2, plate_w/2]];

// Outline shrunk by 'inset'; the offset sandwich rounds both convex and concave corners.
module outline(inset = 0)
    offset(r = -inset) offset(r = corner_r) offset(r = -2*corner_r) offset(r = corner_r) polygon(outline_pts);

// Signed distance from point p to the (unrounded) outline shrunk by 'inset' (<= 0: inside).
// Distance to the nearest edge, negative when inside (even-odd crossing test).
function seg_dist(p, a, b) =
    let(ab = b - a, t = max(0, min(1, ((p - a) * ab) / (ab * ab)))) norm(p - (a + t * ab));
function inside(p, pts) =
    let(n = len(pts),
        hits = [for (i = [0 : n - 1]) let(a = pts[i], b = pts[(i + 1) % n])
                if ((a[1] > p[1]) != (b[1] > p[1]) &&
                    p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) 1])
    len(hits) % 2 == 1;
function outline_sd(p, inset) =
    let(n = len(outline_pts),
        d = min([for (i = [0 : n - 1]) seg_dist(p, outline_pts[i], outline_pts[(i + 1) % n])]))
    (inside(p, outline_pts) ? -d : d) + inset;

// Bounding box of the outline: [[xmin, ymin], [xmax, ymax]]
bbox = [[min([for (q = outline_pts) q[0]]), min([for (q = outline_pts) q[1]])],
        [max([for (q = outline_pts) q[0]]), max([for (q = outline_pts) q[1]])]];

// Cells crossing the rim are clipped to it, but only if they reach at least min_open inside
// it (measured across flats from the rim): no hair-thin slits cut into the rim.
function cell_keep(c) = cell_face/2 - outline_sd(c, rim_w) >= min_open;

module base() {
    // grid stays anchored on the origin; loop over enough cells to cover the bounding box
    nx = ceil(max(abs(bbox[0][0]), abs(bbox[1][0])) / col_dx) + 1;
    ny = ceil(max(abs(bbox[0][1]), abs(bbox[1][1])) / pitch) + 1;
    difference() {
        linear_extrude(plate_t) outline();
        intersection() {
            translate([0, 0, -1]) linear_extrude(plate_t + 2) outline(rim_w);
            for (i = [-nx : nx], j = [-ny : ny]) let(c = cell_pos(i, j))
                if (cell_keep(c)) translate(c) cell_shape(1);
        }
    }
}

// Example part: a square flange with a boss underneath. Real parts get the same boss.
module mount_mounted()
    difference() {
        union() {
            taper_boss();
            translate([-mount_w/2, -mount_w/2, plate_t + standoff - 0.01]) cube([mount_w, mount_w, mount_t + 0.01]);
        }
        translate([0, 0, -1]) cylinder(d = m3_clear, h = plate_t + standoff + mount_t + 2);
    }

module wedge_mounted()
    difference() {
        union() {
            translate([0, 0, plate_t]) mirror([0, 0, 1]) taper_boss();
            translate([0, 0, -standoff - wedge_base]) cylinder(r = R(cell_face - 2*fit_clr), h = wedge_base + 0.01, $fn = 6);
        }
        translate([0, 0, -standoff - wedge_base - 1]) cylinder(d = m3_clear, h = taper_h + standoff + wedge_base + 2);
        translate([0, 0, -standoff - wedge_base - 0.01]) rotate(30) cylinder(r = R(nut_af), h = nut_h, $fn = 6);
    }

module screw_ghost() {   // M3x12 socket head, preview only
    top = plate_t + standoff + mount_t;
    color("DimGray") { translate([0, 0, top]) cylinder(d = 5.5, h = 3); translate([0, 0, top - 12]) cylinder(d = 3, h = 12); }
}

module clamp_set() { color("Orange") mount_mounted(); color("Gold") wedge_mounted(); if (show_screw) screw_ghost(); }

if (part == "base") base();
else if (part == "mount") translate([0, 0, plate_t + standoff + mount_t]) rotate([180, 0, 0]) mount_mounted();
else if (part == "wedge") translate([0, 0, standoff + wedge_base]) wedge_mounted();
else if (part == "section") difference() {
    union() { color("SteelBlue") base(); translate(cell_pos(0, 0)) clamp_set(); }
    translate([-500, -500, -10]) cube([1000, 500, 40]);   // cut at y = 0, look from -Y
}
else { color("SteelBlue") base(); for (c = [[0, 0], [4, 1], [-5, -1]]) translate(cell_pos(c[0], c[1])) clamp_set(); }
