"""Makes the world's small things in Blender (headless, `pip install bpy`): street furniture, playground gear, yard clutter, rocks and logs,
tombstones, farm and lake pieces, and the two big landmarks (water tower, silo). Every prop is built from boxes, prisms and cones in
metres, centred on its footprint at the origin, standing on z = 0, its front facing -y (which is +z in Godot, towards the street).

Output: assets/props/props.glb (one object per prop, named prop_<name>, one surface per paint: p_wood, p_metal, ...; the game maps each
surface to a palette colour, and "p_main" to a colour chosen per instance) and assets/props/props.json (size and collision of each).

Run:  python3 tools/make_props.py [--preview]        (--preview renders a gallery to /tmp/props.png)
"""
import argparse
import json
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bpy  # noqa: E402
import make_houses as H  # noqa: E402
from make_houses import Part  # noqa: E402
from mathutils import Vector  # noqa: E402

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "assets", "props")
SURFACES = ["p_main", "p_metal", "p_wood", "p_red", "p_white", "p_yellow", "p_green", "p_blue", "p_dark", "p_concrete", "p_stone",
            "p_plastic", "p_glass", "p_straw", "p_rust", "p_orange"]
H.MATERIALS.extend(SURFACES)
BIG = 1000.0          # "no subdivision": a prop's faces are single quads
X, Y, Z = H.X, H.Y, H.Z


class Prop(Part):
    """A Part with a few more shapes."""

    def quad4(self, a, b, c, d, mat):
        """A flat quad from four corners, facing the way (b - a) x (d - a) points."""
        a, b, c, d = Vector(a), Vector(b), Vector(c), Vector(d)
        base = len(self.verts)
        self.verts.extend([a, b, c, d])
        self.faces.append(([base, base + 1, base + 2, base + 3], mat, [(0, 0), (1, 0), (1, 1), (0, 1)]))

    def box(self, lo, hi, mat, cell=BIG, bottom=True):
        Part.box(self, lo, hi, mat, cell, bottom)

    def prism(self, centre, radius, z0, z1, mat, n=8, top=True, bottom=False, taper=1.0, rot=0.0, scale=(1.0, 1.0)):
        """A vertical n-sided prism (a cylinder when n is large); taper scales the top ring."""
        cx, cy = centre
        ring0 = [Vector((cx + math.cos(rot + math.tau * k / n) * radius * scale[0], cy + math.sin(rot + math.tau * k / n) * radius * scale[1], z0)) for k in range(n)]
        ring1 = [Vector((cx + math.cos(rot + math.tau * k / n) * radius * taper * scale[0], cy + math.sin(rot + math.tau * k / n) * radius * taper * scale[1], z1)) for k in range(n)]
        for k in range(n):
            k2 = (k + 1) % n
            # outward facing: counter-clockwise seen from above, bottom edge then up
            self.quad4(ring0[k], ring0[k2], ring1[k2], ring1[k], mat)
        if top and taper > 0.0:
            c = Vector((cx, cy, z1))
            for k in range(n):
                self.tri(c, ring1[k], ring1[(k + 1) % n], mat, X, Y)
        if bottom:
            c = Vector((cx, cy, z0))
            for k in range(n):
                self.tri(c, ring0[(k + 1) % n], ring0[k], mat, X, Y)

    def cone(self, centre, radius, z0, z1, mat, n=8, rot=0.0):
        cx, cy = centre
        ring = [Vector((cx + math.cos(rot + math.tau * k / n) * radius, cy + math.sin(rot + math.tau * k / n) * radius, z0)) for k in range(n)]
        apex = Vector((cx, cy, z1))
        for k in range(n):
            self.tri(ring[k], ring[(k + 1) % n], apex, mat, X, Y)
        c = Vector((cx, cy, z0))
        for k in range(n):
            self.tri(c, ring[(k + 1) % n], ring[k], mat, X, Y)

    def prism_x(self, centre_yz, radius, x0, x1, mat, n=8):
        """A prism lying along x."""
        cy, cz = centre_yz
        ring0 = [Vector((x0, cy + math.cos(math.tau * k / n) * radius, cz + math.sin(math.tau * k / n) * radius)) for k in range(n)]
        ring1 = [Vector((x1, v.y, v.z)) for v in ring0]
        for k in range(n):
            k2 = (k + 1) % n
            # outward facing: (b - a) x (d - a) must point away from the axis, so the first edge goes round the ring and the second along x
            self.quad4(ring0[k], ring0[k2], ring1[k2], ring1[k], mat)
        c0 = Vector((x0, cy, cz))
        c1 = Vector((x1, cy, cz))
        for k in range(n):
            self.tri(c1, ring1[k], ring1[(k + 1) % n], mat, Y, Z)
            self.tri(c0, ring0[(k + 1) % n], ring0[k], mat, Y, Z)

    def blob(self, centre, radii, mat, seed, bumps=0.22, detail=1):
        """A lumpy low-poly rock: an icosphere pushed about, flat shaded."""
        rng = random.Random(seed)
        t = (1.0 + math.sqrt(5.0)) / 2.0
        verts = [(-1, t, 0), (1, t, 0), (-1, -t, 0), (1, -t, 0), (0, -1, t), (0, 1, t), (0, -1, -t), (0, 1, -t), (t, 0, -1), (t, 0, 1), (-t, 0, -1), (-t, 0, 1)]
        verts = [Vector(v).normalized() for v in verts]
        tris = [(0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11), (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
                (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9), (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1)]
        for _ in range(detail):
            cache = {}

            def mid(i, j):
                key = (min(i, j), max(i, j))
                if key not in cache:
                    verts.append(((verts[i] + verts[j]) * 0.5).normalized())
                    cache[key] = len(verts) - 1
                return cache[key]
            nt = []
            for a, b, c in tris:
                ab, bc, ca = mid(a, b), mid(b, c), mid(c, a)
                nt += [(a, ab, ca), (b, bc, ab), (c, ca, bc), (ab, bc, ca)]
            tris = nt
        pushed = [v * (1.0 + rng.uniform(-bumps, bumps)) for v in verts]
        pts = [Vector((centre[0] + v.x * radii[0], centre[1] + v.y * radii[1], centre[2] + v.z * radii[2])) for v in pushed]
        for a, b, c in tris:
            pa, pb, pc = pts[a], pts[b], pts[c]
            if pa.z < centre[2] - radii[2] * 0.55 and pb.z < centre[2] - radii[2] * 0.55 and pc.z < centre[2] - radii[2] * 0.55:
                continue                            # the part buried in the ground
            n = (pb - pa).cross(pc - pa)
            if n.dot((pa + pb + pc) / 3.0 - Vector(centre)) < 0:
                pb, pc = pc, pb
            self.tri(pa, pb, pc, mat, X, Y)


# ---- the props -------------------------------------------------------------------------------------------------------------------------

def stop_sign():
    p = Prop("prop_stop_sign")
    p.box((-0.035, -0.035, 0), (0.035, 0.035, 2.7), "p_metal")
    n = 8
    r = 0.4
    cz = 2.35
    face = [Vector((math.cos(math.pi / 8 + math.tau * k / n) * r, -0.045, cz + math.sin(math.pi / 8 + math.tau * k / n) * r)) for k in range(n)]
    c = Vector((0, -0.045, cz))
    for k in range(n):
        p.tri(c, face[(k + 1) % n], face[k], "p_red", X, Z)
    inner = [Vector((v.x * 0.82, -0.047, cz + (v.z - cz) * 0.82)) for v in face]
    for k in range(n):
        p.tri(Vector((0, -0.047, cz)), inner[(k + 1) % n], inner[k], "p_white", X, Z)
    inner2 = [Vector((v.x * 0.9, -0.049, cz + (v.z - cz) * 0.9)) for v in face]
    for k in range(n):
        p.tri(Vector((0, -0.049, cz)), inner2[(k + 1) % n], inner2[k], "p_red", X, Z)
    p.quad4((-0.3, -0.0521, cz - 0.05), (0.3, -0.0521, cz - 0.05), (0.3, -0.0521, cz + 0.07), (-0.3, -0.0521, cz + 0.07), "p_white")
    back = [Vector((math.cos(math.pi / 8 + math.tau * k / n) * r, -0.035, cz + math.sin(math.pi / 8 + math.tau * k / n) * r)) for k in range(n)]
    cb = Vector((0, -0.035, cz))
    for k in range(n):
        p.tri(cb, back[k], back[(k + 1) % n], "p_metal", X, Z)
    return p, {"solid": "cyl", "radius": 0.08, "height": 2.7}


def street_sign():
    p = Prop("prop_street_sign")
    p.box((-0.03, -0.03, 0), (0.03, 0.03, 3.0), "p_metal")
    p.box((-0.5, -0.05, 2.75), (0.5, -0.03, 2.95), "p_green")
    p.box((-0.48, -0.052, 2.77), (0.48, -0.05, 2.93), "p_white")
    p.box((-0.46, -0.054, 2.79), (0.46, -0.052, 2.91), "p_green")
    p.box((-0.05, -0.5, 2.5), (-0.03, 0.5, 2.7), "p_green")
    p.box((-0.052, -0.48, 2.52), (-0.05, 0.48, 2.68), "p_white")
    p.box((-0.054, -0.46, 2.54), (-0.052, 0.46, 2.66), "p_green")
    return p, {"solid": "cyl", "radius": 0.07, "height": 3.0}


def hydrant():
    p = Prop("prop_hydrant")
    p.prism((0, 0), 0.17, 0, 0.12, "p_metal", 8)
    p.prism((0, 0), 0.13, 0.12, 0.62, "p_main", 8)
    p.prism((0, 0), 0.16, 0.62, 0.7, "p_main", 8)
    p.cone((0, 0), 0.14, 0.7, 0.86, "p_main", 8)
    p.prism_x((0, 0.38), 0.07, -0.26, 0.26, "p_main", 6)
    p.prism_x((0, 0.38), 0.045, -0.3, -0.26, "p_metal", 6)
    p.prism_x((0, 0.38), 0.045, 0.26, 0.3, "p_metal", 6)
    p.box((-0.05, -0.2, 0.34), (0.05, -0.11, 0.46), "p_main")
    return p, {"solid": "cyl", "radius": 0.2, "height": 0.9}


def mailbox():
    p = Prop("prop_mailbox")
    p.box((-0.04, -0.04, 0), (0.04, 0.04, 1.0), "p_wood")
    p.box((-0.07, -0.07, 0.95), (0.07, 0.07, 1.02), "p_wood")
    p.box((-0.12, -0.28, 1.0), (0.12, 0.28, 1.2), "p_main")
    p.prism_x((0.0, 1.2), 0.12, -0.12, 0.12, "p_main", 8)
    p.box((-0.12, -0.3, 1.0), (0.12, -0.28, 1.19), "p_metal")
    p.box((0.12, -0.2, 1.1), (0.14, -0.16, 1.4), "p_red")
    return p, {"solid": "box", "box": [0.3, 0.7, 1.2], "centre_y": 1.0}


def bench():
    p = Prop("prop_bench")
    for x in (-0.8, 0.8):
        p.box((x - 0.04, -0.22, 0), (x + 0.04, 0.22, 0.42), "p_metal")
        p.box((x - 0.04, 0.18, 0.42), (x + 0.04, 0.26, 0.9), "p_metal")
    for i in range(4):
        y = -0.2 + i * 0.1
        p.box((-0.95, y, 0.42), (0.95, y + 0.08, 0.46), "p_wood")
    for i in range(3):
        z = 0.55 + i * 0.12
        p.box((-0.95, 0.2, z), (0.95, 0.25, z + 0.09), "p_wood")
    return p, {"solid": "box", "box": [1.9, 0.55, 0.9]}


def trash_can():
    p = Prop("prop_trash_can")
    p.prism((0, 0), 0.26, 0, 0.85, "p_green", 8)
    p.prism((0, 0), 0.29, 0.85, 0.93, "p_dark", 8)
    p.box((-0.05, -0.05, 0.93), (0.05, 0.05, 0.98), "p_dark")
    return p, {"solid": "cyl", "radius": 0.3, "height": 0.95}


def bus_stop():
    p = Prop("prop_bus_stop")
    for x in (-1.5, 1.5):
        p.box((x - 0.05, 0.55, 0), (x + 0.05, 0.65, 2.5), "p_metal")
    p.box((-1.7, -0.4, 2.45), (1.7, 0.75, 2.6), "p_main")
    p.box((-1.5, 0.62, 0.5), (1.5, 0.66, 2.4), "p_glass")
    for x in (-1.5, 1.5):
        p.box((x - 0.02, -0.1, 0.5), (x + 0.02, 0.62, 2.4), "p_glass")
    p.box((-1.0, 0.25, 0.42), (1.0, 0.55, 0.47), "p_wood")
    p.box((-1.0, 0.5, 0.47), (1.0, 0.55, 0.95), "p_wood")
    p.box((1.9, -0.05, 0), (1.96, 0.05, 2.5), "p_metal")
    p.box((1.78, -0.07, 2.0), (2.08, -0.05, 2.5), "p_blue")
    return p, {"solid": "box", "box": [3.4, 1.2, 2.6], "centre_y": 0.2}


def utility_pole(transformer=False, name="utility_pole"):
    p = Prop("prop_" + name)
    p.prism((0, 0), 0.16, 0, 9.6, "p_wood", 8, taper=0.8)
    p.box((-1.1, -0.06, 8.75), (1.1, 0.06, 8.9), "p_wood")
    p.box((-0.8, -0.05, 8.4), (-0.7, 0.05, 8.75), "p_wood")
    for x in (-0.95, 0.0, 0.95):
        p.prism((x, 0), 0.04, 8.9, 9.05, "p_blue", 6)
    p.prism((0, 0), 0.04, 9.6, 9.7, "p_blue", 6)
    if transformer:
        p.prism((0.0, -0.32), 0.23, 7.6, 8.3, "p_metal", 8)
        p.box((-0.04, -0.2, 7.9), (0.04, -0.15, 8.1), "p_dark")
    return p, {"solid": "cyl", "radius": 0.18, "height": 9.6}


def traffic_light():
    p = Prop("prop_traffic_light")
    p.prism((0, 0), 0.09, 0, 5.2, "p_metal", 8)
    p.box((-3.3, -0.05, 5.0), (0.05, 0.05, 5.15), "p_metal")
    for x in (-1.2, -2.6):
        p.box((x - 0.17, -0.2, 4.0), (x + 0.17, 0.12, 5.0), "p_dark")
        for k, col in enumerate(("p_red", "p_yellow", "p_green")):
            z = 4.78 - k * 0.3
            p.box((x - 0.1, -0.215, z - 0.09), (x + 0.1, -0.2, z + 0.09), col)
    p.box((-0.1, -0.12, 2.0), (0.1, -0.09, 2.3), "p_white")
    return p, {"solid": "cyl", "radius": 0.12, "height": 5.2}


def dumpster():
    p = Prop("prop_dumpster")
    p.box((-1.0, -0.6, 0.2), (1.0, 0.6, 1.2), "p_main")
    for x in (-0.9, 0.9):
        p.box((x - 0.05, -0.55, 0), (x + 0.05, -0.45, 0.2), "p_dark")
        p.box((x - 0.05, 0.45, 0), (x + 0.05, 0.55, 0.2), "p_dark")
    p.box((-1.04, -0.64, 1.15), (1.04, 0.64, 1.25), "p_dark")
    p.box((-1.0, 0.0, 1.25), (1.0, 0.62, 1.32), "p_dark")
    p.box((-1.04, -0.64, 0.55), (1.04, -0.6, 0.62), "p_dark")
    return p, {"solid": "box", "box": [2.1, 1.3, 1.3]}


def picnic_table():
    p = Prop("prop_picnic_table")
    p.box((-0.9, -0.4, 0.72), (0.9, 0.4, 0.78), "p_wood")
    for y in (-0.8, 0.8):
        p.box((-0.9, y - 0.14, 0.42), (0.9, y + 0.14, 0.47), "p_wood")
    for x in (-0.7, 0.7):
        for sgn in (-1, 1):
            a = Vector((x, 0.0, 0.0))
            p.box((x - 0.04, 0.55 * sgn - 0.04 - 0.1 * (sgn > 0 and 0), 0), (x + 0.04, 0.55 * sgn + 0.04, 0.72), "p_wood")
        p.box((x - 0.04, -0.86, 0.42), (x + 0.04, 0.86, 0.46), "p_wood")
    return p, {"solid": "box", "box": [1.9, 1.9, 0.8]}


def swing_set():
    p = Prop("prop_swing_set")
    for x in (-1.6, 1.6):
        for y in (-0.7, 0.7):
            p.prism((x, y * 0.35), 0.045, 0, 2.5, "p_main", 6)
        p.box((x - 0.04, -0.3, 2.35), (x + 0.04, 0.3, 2.45), "p_main")
    p.prism_x((0, 2.45), 0.05, -1.7, 1.7, "p_main", 8)
    for x in (-0.6, 0.6):
        p.box((x - 0.01, -0.01, 0.55), (x + 0.01, 0.01, 2.45), "p_metal")
        p.box((x - 0.12, -0.1, 0.5), (x + 0.12, 0.1, 0.56), "p_dark")
    for x in (-1.6, 1.6):
        p.prism((x, -0.25), 0.045, 0, 2.5, "p_main", 6, taper=0.4)
        p.prism((x, 0.25), 0.045, 0, 2.5, "p_main", 6, taper=0.4)
    return p, {"solid": "box", "box": [3.5, 0.9, 2.5]}


def slide():
    p = Prop("prop_slide")
    for x in (-0.45, 0.45):
        for y in (0.4, 0.8):
            p.box((x - 0.04, y - 0.04, 0), (x + 0.04, y + 0.04, 1.6), "p_main")
    p.box((-0.5, 0.35, 1.55), (0.5, 0.85, 1.62), "p_wood")
    p.box((-0.5, 0.35, 1.62), (-0.46, 0.85, 2.0), "p_main")
    p.box((0.46, 0.35, 1.62), (0.5, 0.85, 2.0), "p_main")
    for i in range(6):
        p.box((-0.4, 0.88 + i * 0.06, 0.3 * i - 0.02 if i else 0), (0.4, 0.92 + i * 0.06, 0.04 + i * 0.28), "p_metal")
    # the chute: a sloping plank with two edges, from the platform down to the ground at the front
    top = Vector((0, 0.35, 1.5))
    for x0, x1, mat in ((-0.35, 0.35, "p_metal"),):
        p.quad4((x0, 0.35, 1.55), (x1, 0.35, 1.55), (x1, -1.9, 0.1), (x0, -1.9, 0.1), mat)
        p.quad4((x0, -1.9, 0.08), (x1, -1.9, 0.08), (x1, 0.35, 1.53), (x0, 0.35, 1.53), mat)
    for x in (-0.4, 0.34):
        p.quad4((x, 0.35, 1.55), (x + 0.06, 0.35, 1.55), (x + 0.06, -1.9, 0.1), (x, -1.9, 0.1), "p_main")
        p.quad4((x, -1.9, 0.1), (x + 0.06, -1.9, 0.1), (x + 0.06, -1.9, 0.3), (x, -1.9, 0.3), "p_main")
        p.quad4((x + 0.06, 0.35, 1.55), (x, 0.35, 1.55), (x, 0.35, 1.8), (x + 0.06, 0.35, 1.8), "p_main")
    return p, {"solid": "box", "box": [1.2, 3.2, 2.0], "centre_y": -0.5}


def seesaw():
    p = Prop("prop_seesaw")
    p.box((-0.3, -0.12, 0), (0.3, 0.12, 0.45), "p_metal")
    p.box((-1.4, -0.14, 0.42), (1.4, 0.14, 0.5), "p_main")
    for x in (-1.2, 1.2):
        p.box((x - 0.05, -0.18, 0.5), (x + 0.05, 0.18, 0.65), "p_dark")
    return p, {"solid": "box", "box": [2.9, 0.3, 0.7]}


def container():
    p = Prop("prop_container")
    p.box((-3.03, -1.22, 0.05), (3.03, 1.22, 2.59), "p_main")
    for i in range(10):
        x = -2.7 + i * 0.6
        p.box((x - 0.07, -1.25, 0.12), (x + 0.07, -1.22, 2.5), "p_main")
        p.box((x - 0.07, 1.22, 0.12), (x + 0.07, 1.25, 2.5), "p_main")
    p.box((-3.06, -1.25, 0), (3.06, 1.25, 0.1), "p_dark")
    p.box((-3.06, -1.25, 2.55), (3.06, 1.25, 2.62), "p_dark")
    for x in (-3.0, 3.0):
        p.box((x - 0.06, -1.25, 0), (x + 0.06, -1.15, 2.62), "p_dark")
        p.box((x - 0.06, 1.15, 0), (x + 0.06, 1.25, 2.62), "p_dark")
    for sgn in (-1, 1):
        x = 3.1 * sgn
        p.box((x - 0.02, -1.0, 0.2), (x + 0.02, 1.0, 2.4), "p_main")
        for y in (-0.5, 0.5):
            p.box((x - 0.04, y - 0.03, 0.4), (x + 0.04, y + 0.03, 2.2), "p_metal")
    return p, {"solid": "box", "box": [6.2, 2.5, 2.62]}


def barrel():
    p = Prop("prop_barrel")
    p.prism((0, 0), 0.3, 0, 0.9, "p_main", 8)
    for z in (0.15, 0.45, 0.75):
        p.prism((0, 0), 0.315, z, z + 0.04, "p_dark", 8)
    p.prism((0, 0), 0.26, 0.9, 0.93, "p_metal", 8)
    return p, {"solid": "cyl", "radius": 0.32, "height": 0.95}


def crate():
    p = Prop("prop_crate")
    p.box((-0.4, -0.4, 0), (0.4, 0.4, 0.8), "p_wood")
    for z in (0.0, 0.76):
        p.box((-0.43, -0.43, z), (0.43, 0.43, z + 0.05), "p_wood")
    for x in (-0.38, 0.38):
        for y in (-0.38, 0.38):
            p.box((x - 0.05, y - 0.05, 0), (x + 0.05, y + 0.05, 0.8), "p_wood")
    return p, {"solid": "box", "box": [0.86, 0.86, 0.8]}


def pallet():
    p = Prop("prop_pallet")
    for x in (-0.55, 0.0, 0.55):
        p.box((x - 0.06, -0.6, 0), (x + 0.06, 0.6, 0.1), "p_wood")
    for i in range(5):
        y = -0.55 + i * 0.275
        p.box((-0.6, y - 0.05, 0.1), (0.6, y + 0.05, 0.14), "p_wood")
    return p, {"solid": "box", "box": [1.2, 1.2, 0.14]}


def tombstone(kind, name):
    p = Prop("prop_" + name)
    p.box((-0.3, -0.2, 0), (0.3, 0.2, 0.08), "p_stone")
    if kind == "slab":
        p.box((-0.25, -0.06, 0.08), (0.25, 0.06, 0.8), "p_stone")
        p.box((-0.25, -0.065, 0.78), (0.25, 0.065, 0.84), "p_stone")
    elif kind == "cross":
        p.box((-0.07, -0.07, 0.08), (0.07, 0.07, 1.0), "p_stone")
        p.box((-0.3, -0.075, 0.65), (0.3, 0.075, 0.78), "p_stone")
    else:
        p.box((-0.18, -0.18, 0.08), (0.18, 0.18, 0.3), "p_stone")
        p.prism((0, 0), 0.12, 0.3, 1.4, "p_stone", 4, taper=0.45, rot=math.pi / 4)
        p.cone((0, 0), 0.054, 1.4, 1.6, "p_stone", 4, rot=math.pi / 4)
    return p, {"solid": "box", "box": [0.6, 0.4, 1.0]}


def rock(seed, name, radii):
    p = Prop("prop_" + name)
    p.blob((0, 0, radii[2] * 0.45), radii, "p_stone", seed)
    return p, {"solid": "cyl", "radius": max(radii[0], radii[1]) * 0.85, "height": radii[2] * 1.2}


def log():
    p = Prop("prop_log")
    p.prism_x((0.0, 0.26), 0.26, -1.6, 1.6, "p_wood", 8)
    p.prism_x((0.0, 0.26), 0.2, 1.6, 1.62, "p_straw", 8)
    p.box((-0.9, -0.05, 0.18), (-0.8, 0.05, 0.34), "p_wood")
    return p, {"solid": "box", "box": [3.2, 0.52, 0.52], "centre_y": 0.0}


def stump():
    p = Prop("prop_stump")
    p.prism((0, 0), 0.34, 0, 0.55, "p_wood", 8, taper=0.8)
    p.prism((0, 0), 0.27, 0.55, 0.57, "p_straw", 8, taper=1.0)
    for k in range(3):
        a = k * 2.1
        p.box((math.cos(a) * 0.3 - 0.07, math.sin(a) * 0.3 - 0.07, 0), (math.cos(a) * 0.3 + 0.07, math.sin(a) * 0.3 + 0.07, 0.2), "p_wood")
    return p, {"solid": "cyl", "radius": 0.34, "height": 0.6}


def water_tower():
    p = Prop("prop_water_tower")
    h = 13.0
    for sx in (-1, 1):
        for sy in (-1, 1):
            p.prism((sx * 3.0, sy * 3.0), 0.22, 0, h, "p_metal", 6, taper=0.9)
    for z in (4.0, 8.0, 12.0):
        for sgn in (-1, 1):
            p.box((-3.0, sgn * 3.0 - 0.07, z - 0.07), (3.0, sgn * 3.0 + 0.07, z + 0.07), "p_metal")
            p.box((sgn * 3.0 - 0.07, -3.0, z - 0.07), (sgn * 3.0 + 0.07, 3.0, z + 0.07), "p_metal")
    p.prism((0, 0), 4.3, h, h + 0.3, "p_dark", 12)
    p.prism((0, 0), 4.2, h + 0.3, h + 6.4, "p_main", 12)
    for z in (h + 1.2, h + 4.6):
        p.prism((0, 0), 4.26, z, z + 0.2, "p_metal", 12)
    p.prism((0, 0), 4.2, h + 6.4, h + 6.6, "p_dark", 12, taper=1.0)
    p.cone((0, 0), 4.3, h + 6.4, h + 8.6, "p_metal", 12)
    p.box((-0.15, -4.35, 0), (0.15, -4.2, h + 6.2), "p_dark")
    p.box((-0.5, -4.4, h + 6.0), (0.5, -4.2, h + 6.2), "p_dark")
    p.prism((0, 0), 0.2, h + 8.6, h + 9.4, "p_metal", 6)
    return p, {"solid": "box", "box": [6.8, 6.8, h]}


def silo():
    p = Prop("prop_silo")
    p.prism((0, 0), 2.6, 0, 12.0, "p_main", 12)
    for z in (1.5, 3.5, 5.5, 7.5, 9.5, 11.5):
        p.prism((0, 0), 2.66, z, z + 0.12, "p_metal", 12)
    p.prism((0, 0), 2.6, 12.0, 12.2, "p_dark", 12, taper=1.0)
    p.cone((0, 0), 2.7, 12.0, 14.0, "p_metal", 12)
    p.prism((0, 0), 0.25, 14.0, 14.5, "p_metal", 6)
    p.box((-0.12, -2.75, 0.2), (0.12, -2.6, 12.2), "p_metal")
    return p, {"solid": "cyl", "radius": 2.7, "height": 12.0}


def hay_bale_round():
    p = Prop("prop_hay_bale")
    p.prism_x((0.0, 0.7), 0.7, -0.6, 0.6, "p_straw", 10)
    p.prism_x((0.0, 0.7), 0.5, 0.6, 0.64, "p_wood", 10)
    p.prism_x((0.0, 0.7), 0.5, -0.64, -0.6, "p_wood", 10)
    return p, {"solid": "box", "box": [1.3, 1.4, 1.4], "centre_y": 0.0}


def hay_bale_square():
    p = Prop("prop_hay_square")
    p.box((-0.5, -0.23, 0), (0.5, 0.23, 0.45), "p_straw")
    for x in (-0.25, 0.25):
        p.box((x - 0.015, -0.235, 0), (x + 0.015, 0.235, 0.455), "p_wood")
    return p, {"solid": "box", "box": [1.0, 0.46, 0.45]}


def boat():
    p = Prop("prop_boat")
    L, W, D = 1.9, 0.62, 0.42
    prof = [(-L, 0.0), (-L * 0.55, W * 0.85), (0.0, W), (L * 0.6, W * 0.8), (L, 0.0)]
    pts_top = [Vector((x, y, D)) for x, y in prof] + [Vector((x, -y, D)) for x, y in reversed(prof[1:-1])]
    keel = [Vector((x, 0.0, 0.0)) for x, _ in prof]
    n = len(prof)
    for side in (1, -1):
        for k in range(n - 1):
            a = Vector((prof[k][0], side * prof[k][1], D))
            b = Vector((prof[k + 1][0], side * prof[k + 1][1], D))
            c = Vector((prof[k + 1][0], side * prof[k + 1][1] * 0.45, 0.0))
            d = Vector((prof[k][0], side * prof[k][1] * 0.45, 0.0))
            if side > 0:
                p.quad4(a, d, c, b, "p_main")
                p.quad4(a, b, c, d, "p_white")
            else:
                p.quad4(a, b, c, d, "p_main")
                p.quad4(a, d, c, b, "p_white")
    for x in (-0.9, 0.2, 1.0):
        p.box((x - 0.07, -W * 0.95, D - 0.06), (x + 0.07, W * 0.95, D), "p_wood")
    return p, {"solid": "box", "box": [3.8, 1.3, 0.45]}


def dock():
    p = Prop("prop_dock")
    for i in range(24):
        y = -3.0 + i * 0.25
        p.box((-0.9, y, 0.38), (0.9, y + 0.22, 0.46), "p_wood")
    for y in (-3.0, 0.0, 3.0):
        for x in (-0.95, 0.95):
            p.prism((x, y), 0.07, -0.8, 0.9, "p_wood", 6)
    for x in (-0.6, 0.6):
        p.box((x - 0.05, -3.0, 0.3), (x + 0.05, 3.2, 0.38), "p_wood")
    return p, {"solid": "none"}


def tyres():
    p = Prop("prop_tyres")
    for i in range(3):
        p.prism((0.0, 0.0), 0.38, i * 0.2, i * 0.2 + 0.19, "p_dark", 8, top=False, bottom=False)
        p.prism((0.0, 0.0), 0.2, i * 0.2, i * 0.2 + 0.19, "p_dark", 8, taper=1.0, top=True)
    return p, {"solid": "cyl", "radius": 0.4, "height": 0.6}


def trash_bags():
    p = Prop("prop_trash_bags")
    for k, (x, y, r) in enumerate(((0.0, 0.0, 0.34), (0.45, 0.1, 0.28), (-0.3, 0.35, 0.3))):
        p.blob((x, y, r * 0.8), (r, r, r * 0.85), "p_dark", 7 + k, bumps=0.14, detail=0)
    return p, {"solid": "none"}


def flagpole():
    p = Prop("prop_flagpole")
    p.prism((0, 0), 0.06, 0, 8.0, "p_metal", 6, taper=0.6)
    p.cone((0, 0), 0.1, 8.0, 8.2, "p_yellow", 6)
    p.box((0.05, -0.01, 6.6), (1.5, 0.01, 7.8), "p_red")
    p.box((0.05, -0.012, 6.6), (0.7, 0.012, 7.2), "p_blue")
    return p, {"solid": "cyl", "radius": 0.08, "height": 8.0}


def gas_pump():
    p = Prop("prop_gas_pump")
    p.box((-0.3, -0.2, 0.0), (0.3, 0.2, 1.65), "p_main")
    p.box((-0.32, -0.22, 1.5), (0.32, 0.22, 1.7), "p_dark")
    p.box((-0.22, -0.215, 1.1), (0.22, -0.2, 1.45), "p_glass")
    p.box((0.3, -0.05, 0.8), (0.4, 0.05, 1.2), "p_dark")
    return p, {"solid": "box", "box": [0.64, 0.44, 1.7]}


PROPS = [stop_sign, street_sign, hydrant, mailbox, bench, trash_can, bus_stop, utility_pole, lambda: utility_pole(True, "utility_pole_t"), traffic_light, dumpster,
         picnic_table, swing_set, slide, seesaw, container, barrel, crate, pallet,
         lambda: tombstone("slab", "tombstone_a"), lambda: tombstone("cross", "tombstone_b"), lambda: tombstone("obelisk", "tombstone_c"),
         lambda: rock(11, "rock_a", (0.8, 0.65, 0.55)), lambda: rock(23, "rock_b", (0.5, 0.45, 0.35)), lambda: rock(37, "rock_c", (1.7, 1.3, 1.0)),
         log, stump, water_tower, silo, hay_bale_round, hay_bale_square, boat, dock, tyres, trash_bags, flagpole, gas_pump]


# ---- export ----------------------------------------------------------------------------------------------------------------------------

def finish_object(prop):
    obj = H.to_object(prop)
    zs = [v.z for v in prop.verts]
    z_top = max(max(zs), 0.1)
    attr = obj.data.color_attributes.new("Col", "BYTE_COLOR", "POINT")
    for i, v in enumerate(obj.data.vertices):
        # cheap shading: darker near the ground and in the lower part of a tall thing, so it sits in its place
        k = min(1.0, max(0.0, v.co.z / max(min(z_top, 3.0), 0.5)))
        g = 0.62 + 0.38 * math.sqrt(k)
        attr.data[i].color = (g, g, g, 1.0)
    return obj


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--preview", action="store_true")
    parser.add_argument("--gallery", default="", help="with --preview: only these props, comma separated, drawn larger")
    args = parser.parse_args()
    shown = set(args.gallery.split(",")) if args.gallery else None
    H.reset_scene()
    info = {"props": []}
    objs = []
    for build in PROPS:
        prop, meta = build()
        obj = finish_object(prop)
        xs = [v.x for v in prop.verts]
        ys = [v.y for v in prop.verts]
        zs = [v.z for v in prop.verts]
        entry = {"name": prop.name[len("prop_"):], "size": [round(max(xs) - min(xs), 3), round(max(ys) - min(ys), 3), round(max(zs) - min(zs), 3)],
                 "min": [round(min(xs), 3), round(min(ys), 3), round(min(zs), 3)], "triangles": sum(len(f[0]) - 2 for f in prop.faces)}
        entry.update(meta)
        info["props"].append(entry)
        objs.append(obj)
    # lay them out in a row for the preview, then put them back at the origin for the export
    if args.preview:
        x = 0.0
        for obj, e in zip(objs, info["props"]):
            if shown is not None and e["name"] not in shown:
                obj.hide_render = True
                continue
            obj.location = (x + e["size"][0] / 2 - (e["min"][0] + e["size"][0] / 2), 0.0, 0.0)
            x += max(e["size"][0], 1.2) + 0.8
        render_gallery(objs, x)
        for obj in objs:
            obj.hide_render = False
        for obj in objs:
            obj.location = (0, 0, 0)
    os.makedirs(OUT, exist_ok=True)
    bpy.ops.object.select_all(action="DESELECT")
    for obj in objs:
        obj.select_set(True)
    bpy.ops.export_scene.gltf(filepath=os.path.join(OUT, "props.glb"), use_selection=True, export_format="GLB", export_vertex_color="ACTIVE",
                              export_all_vertex_colors=False, export_normals=True, export_texcoords=True, export_materials="EXPORT",
                              export_image_format="NONE", export_yup=True)
    json.dump(info, open(os.path.join(OUT, "props.json"), "w"), indent=1)
    print("props:", len(info["props"]), "triangles:", sum(e["triangles"] for e in info["props"]))


def render_gallery(objs, width):
    scene = bpy.context.scene
    palette = {"p_main": (0.6, 0.15, 0.12), "p_metal": (0.5, 0.52, 0.55), "p_wood": (0.4, 0.28, 0.17), "p_red": (0.7, 0.08, 0.06),
               "p_white": (0.9, 0.9, 0.86), "p_yellow": (0.9, 0.7, 0.1), "p_green": (0.14, 0.34, 0.2), "p_blue": (0.15, 0.28, 0.55),
               "p_dark": (0.08, 0.08, 0.09), "p_concrete": (0.6, 0.58, 0.55), "p_stone": (0.5, 0.5, 0.48), "p_plastic": (0.2, 0.45, 0.25),
               "p_glass": (0.2, 0.3, 0.38), "p_straw": (0.72, 0.6, 0.3), "p_rust": (0.45, 0.24, 0.14), "p_orange": (0.88, 0.45, 0.1)}
    for name, col in palette.items():
        m = bpy.data.materials[name]
        m.node_tree.nodes.get("Principled BSDF").inputs["Base Color"].default_value = (*col, 1.0)
    bpy.ops.mesh.primitive_plane_add(size=max(width * 2, 100), location=(width / 2, 0, 0))
    scene.render.resolution_x = 2400
    scene.render.resolution_y = 700
    scene.cycles.samples = 24
    cam_data = bpy.data.cameras.new("cam")
    cam = bpy.data.objects.new("cam", cam_data)
    scene.collection.objects.link(cam)
    cam.location = (width / 2, -width * 0.62, width * 0.20)
    direction = Vector((width / 2, 0, 1.0)) - cam.location
    cam.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    cam_data.lens = 38
    scene.camera = cam
    sun = bpy.data.lights.new("sun", "SUN")
    sun.energy = 3.0
    so = bpy.data.objects.new("sun", sun)
    scene.collection.objects.link(so)
    so.rotation_euler = (math.radians(50), math.radians(10), math.radians(30))
    scene.render.filepath = "/tmp/props.png"
    bpy.ops.render.render(write_still=True)
    for o in (cam, so):
        bpy.data.objects.remove(o)
    plane = [o for o in bpy.data.objects if o.type == "MESH" and o.name.startswith("Plane")]
    for o in plane:
        bpy.data.objects.remove(o)


if __name__ == "__main__":
    main()
