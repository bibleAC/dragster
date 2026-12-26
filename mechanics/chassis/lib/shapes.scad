// Shared shapes: hex lightening windows, the parts' screw-down feet, wheels, spur gear, screw-head ghosts.
// Included by ../layout.scad (uses its settings); not meant to be opened on its own.

function vsum(v, i = 0) = i >= len(v) ? [0, 0] : v[i] + vsum(v, i + 1);
function cross2(a, b, c) = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
function hull_edge(P, i, j) = i != j && norm(P[j] - P[i]) > 1e-6 && min([for (k = P) cross2(P[i], P[j], k)]) >= -1e-6;
// distance of q inside the convex hull of P (negative outside)
function hull_depth(P, q) = min([for (i = [0 : len(P) - 1], j = [0 : len(P) - 1]) if (hull_edge(P, i, j)) cross2(P[i], P[j], q) / norm(P[j] - P[i])]);
module hull_of(P) hull() for (q = P) translate(q) square(0.01, center = true);
function rect_pts(size, c = [0, 0]) = [for (x = [-1, 1], y = [-1, 1]) c + [x * size[0] / 2, y * size[1] / 2]];

// hex windows (across flats f, wall w) that stay whole inside the convex outline P, `border` from its edge,
// and keep avoid_r + border away from every point in `avoid` (screw holes, bosses)
module hex_windows_in(P, f = 5, w = 1.4, border = 2, avoid = [], avoid_r = 0) {
    p = f + w; dx = p * sqrt(3) / 2;
    c = vsum(P) / len(P);
    span = [max([for (q = P) q[0]]) - min([for (q = P) q[0]]), max([for (q = P) q[1]]) - min([for (q = P) q[1]])];
    ni = ceil(span[0] / dx / 2) + 1; nj = ceil(span[1] / p / 2) + 1;
    for (i = [-ni : ni], j = [-nj : nj]) let(h = c + [i * dx, j * p + (abs(i) % 2 == 0 ? 0 : p / 2)])
        if (hull_depth(P, h) >= border + R(f) && min(concat([1e9], [for (a = avoid) norm(h - a)])) >= avoid_r + border + R(f))
            translate(h) circle(r = R(f), $fn = 6);
}
// the same in a centred rectangle
module hex_windows(size = [20, 20], f = 6, w = 1.6, border = 2) hex_windows_in(rect_pts(size), f, w, border);

// M3 socket head on top of a foot, so the collision check sees the screw and the room it needs
module screw_head(p, z) if (!printing) color("#222") translate([p[0], p[1], z]) cylinder(d = head_d, h = 3);
// foot of a part: a plate joining its mounting points, an M3 clearance hole and a screw head at each
module foot_2d(points) difference() {
    hull() for (p = points) translate(p) circle(d = boss_d + 2);
    for (p = points) translate(p) circle(d = m3_clear, $fn = 24);
}
module flange(points) {
    color("Orange") translate([0, 0, ptop]) linear_extrude(foot_t) foot_2d(points);
    for (p = points) screw_head(p, ftop);
}

// wheel with a cast tyre (what test_wheel.scad makes), for the layout; axis along y
module cast_wheel(D, w, t, bore = 4, hub_col = "Gainsboro") rotate([90, 0, 0]) {
    color(hub_col) difference() {
        cylinder(d = D - 2 * t, h = w, center = true);
        cylinder(d = bore, h = w + 2, center = true);
        for (a = [0 : 60 : 300]) rotate(a) translate([D / 4 - 1.5, 0, 0]) cylinder(r = R(D / 7), h = w + 2, center = true, $fn = 6);
    }
    color("#1b1b1b") difference() { cylinder(d = D, h = w, center = true); cylinder(d = D - 2 * t, h = w + 2, center = true); }
}
// spur gear (simplified teeth), axis along y
module spur(z = 75, m = 0.5, w = 5, bore = 4) {
    color("DarkOrange") rotate([90, 0, 0]) linear_extrude(w, center = true) difference() {
        union() { circle(r = m * z / 2 - 0.6 * m, $fn = 96);
                  for (k = [0 : z - 1]) rotate(k * 360 / z) translate([m * z / 2 - 0.6 * m, 0]) polygon([[-0.3, -0.8 * m], [1.6 * m, -0.35 * m], [1.6 * m, 0.35 * m], [-0.3, 0.8 * m]]); }
        circle(d = bore);
        for (a = [0 : 60 : 300]) rotate(a) translate([m * z / 4, 0]) circle(r = R(m * z / 3.2), $fn = 6);
    }
}
