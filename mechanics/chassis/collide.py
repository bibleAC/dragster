# Pairwise collision / clearance check of layout.scad parts, over a steering sweep.
# Usage: python3 collide.py layout.scad stl_dir   (needs openscad, pip: trimesh manifold3d python-fcl networkx scipy)
# Exports every part (moving ones at each steer angle), reports overlaps > 0.05 mm³ and gaps < 1 mm.
import subprocess, itertools, sys, os, numpy as np, trimesh, manifold3d as m3d, fcl
SCAD = sys.argv[1]; OUT = sys.argv[2]
STATIC = ["base","skirt","rear_wheels","axle","spur","motor","pod","cradle","ballast","battery","beam","cam_piece","camera",
          "servo","servo_tower","pcb_spacers","pcb","fan","fan_mount","fan_esc"]
MOVING = ["knuckles","front_wheels","tie_rod","horn","drag_link"]
STEERS = [-20, -15, 0, 15, 20]
FLANGED = ["pod","beam","servo_tower","pcb_spacers","fan_mount"]
TOUCH = {frozenset(p) for p in [("axle","rear_wheels"),("axle","spur"),("axle","pod"),("motor","pod"),("pod","cradle"),("beam","cam_piece"),("ballast","battery"),("base","skirt"),("base","fan"),("base","fan_esc"),("motor","spur"),("servo","servo_tower"),("knuckles","beam"),
         ("knuckles","front_wheels"),("horn","servo"),("drag_link","horn"),("drag_link","knuckles"),("tie_rod","knuckles"),
         ("camera","cam_piece"),("pcb","pcb_spacers"),("fan","fan_mount"),("rear_wheels","pod"),("battery","cradle"),("ballast","cradle"),("spur","rear_wheels")]
         + [("base", f) for f in FLANGED]}
GAP = 1.0
def export(name, steer):
    f = f"{OUT}/{name}_{steer}.stl" if name in MOVING else f"{OUT}/{name}.stl"
    if not os.path.exists(f):
        subprocess.run(["openscad","-o",f,"-D",f'part="{name}"',"-D",f"steer={steer}",SCAD],check=True,capture_output=True)
    return f
def load(f):
    t = trimesh.load(f, force="mesh"); t.merge_vertices()
    man = m3d.Manifold(m3d.Mesh(vert_properties=np.asarray(t.vertices,np.float32), tri_verts=np.asarray(t.faces,np.uint32)))
    bvh = fcl.BVHModel(); bvh.beginModel(len(t.vertices), len(t.faces)); bvh.addSubModel(t.vertices, t.faces); bvh.endModel()
    return t, man, fcl.CollisionObject(bvh, fcl.Transform())
cache = {}
def get(name, steer):
    f = export(name, steer)
    if f not in cache: cache[f] = load(f)
    return cache[f]
found = {}
for steer in STEERS:
    names = STATIC + MOVING
    for a, b in itertools.combinations(names, 2):
        if a in STATIC and b in STATIC and steer != 0: continue
        ta, ma, oa = get(a, steer); tb, mb, ob = get(b, steer)
        lo = np.maximum(ta.bounds[0], tb.bounds[0]) - GAP; hi = np.minimum(ta.bounds[1], tb.bounds[1]) + GAP
        if np.any(lo > hi): continue
        inter = ma ^ mb; vol = inter.volume(); bb = inter.bounding_box() if vol > 0.05 else None
        req = fcl.DistanceRequest(); res = fcl.DistanceResult(); d = fcl.distance(oa, ob, req, res)
        touch = frozenset((a, b)) in TOUCH
        if vol > 0.05 or (not touch and d < GAP):
            key = (a, b)
            found.setdefault(key, []).append((steer, vol, d, bb if bb else res.nearest_points[0]))
for (a, b), hits in sorted(found.items()):
    touch = frozenset((a, b)) in TOUCH
    worst = max(hits, key=lambda h: (h[1], -h[2]))
    st = [h[0] for h in hits]
    kind = "OVERLAP" if worst[1] > 0.05 else "tight"
    if kind == "tight" and a in FLANGED + ["pcb"] and b in FLANGED + ["pcb"] and worst[2] >= 0.35: kind = "pads"   # neighbouring cells, 0.4 mm by design
    p = np.round(np.asarray(worst[3]), 1)
    print(f"{kind:7s} {a} x {b}: {worst[1]:.1f} mm³ overlap, min gap {max(worst[2],0):.2f} mm at {p.tolist()}, steer {st}{' (joint/mating pair)' if touch else ''}")
