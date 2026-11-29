"""Generates the buildings other than the single-storey houses (two-storey houses, apartments, shops, warehouses, a church ...) in Blender
(headless, `pip install bpy`) from blueprints, using the room-based engine in bkit.py, and exports them for Godot with the same
objects as the houses: exterior, interior, glass, lod, collision_solid, collision_walk (see make_houses.py).

Output: assets/buildings/<key>.glb for each blueprint, and assets/buildings/buildings.json describing them to the world generator.

Run:  python3 tools/make_buildings.py [--only key,key] [--preview]       (--preview renders /tmp/building_<key>.png)
"""
import argparse
import json
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bkit  # noqa: E402  (brings in bpy and make_houses)
import bpy  # noqa: E402
import make_houses as H  # noqa: E402
from bkit import Building, Room, SLAB  # noqa: E402
from make_houses import FLOOR, T, PT, CEIL, DOOR_H, OVERHANG, shed_roof  # noqa: E402
from mathutils import Vector  # noqa: E402

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "assets", "buildings")

# surface names the engine adds to the house kit's list
H.MATERIALS.extend(["awning", "floor_concrete", "floor_checker", "metal", "stair", "sign", "wall_base"])


# ---- shared pieces ---------------------------------------------------------------------------------------------------------------------

def porch(b, door_x, depth=1.9, width=3.4):
    """A porch slab with two posts and a sloping roof over it, in front of the front door (y < 0)."""
    top = b.levels[0]["ceil"]
    b.ext.box((door_x - width / 2, -depth, 0), (door_x + width / 2, 0, FLOOR), "porch", 0.5)
    b.lod.box((door_x - width / 2, -depth, 0), (door_x + width / 2, 0, FLOOR), "porch", 1.0)
    b.walk.add((door_x - width / 2, -depth, -0.5), (door_x + width / 2, 0, FLOOR))
    for px in (door_x - width / 2 + 0.12, door_x + width / 2 - 0.12):
        b.ext.box((px - 0.07, -depth + 0.05, FLOOR), (px + 0.07, -depth + 0.19, top - 0.6), "trim", 0.5)
        b.solid.add((px - 0.1, -depth + 0.02, 0), (px + 0.1, -depth + 0.22, top))
    for part in (b.ext, b.lod):
        shed_roof(part, door_x - width / 2 - 0.2, door_x + width / 2 + 0.2, 0.0, depth + 0.25, top - 0.45, top - 0.62)
    b.extra_min_z = max(b.extra_min_z, depth)
    b.porch = True


def chimney(b, x, y, z_base, z_top, size=0.55):
    """A masonry chimney stack through the roof: a box from inside the roof up to z_top, with a cap."""
    for part in (b.ext, b.lod):
        part.box((x - size / 2, y - size / 2, z_base), (x + size / 2, y + size / 2, z_top), "porch", 0.5)
        part.box((x - size / 2 - 0.05, y - size / 2 - 0.05, z_top), (x + size / 2 + 0.05, y + size / 2 + 0.05, z_top + 0.08), "trim", 0.5)
    b.height = max(b.height, z_top + 0.1)


def put(b, level, lo, hi, mat, block=True):
    """Furniture of the ordinary rooms: left out where it would block a doorway."""
    b.put(level, lo, hi, mat, block, clear=True)


def bed(b, level, x, y, along="y", width=1.5, length=2.0, head_at="+"):
    """A bed with a headboard at one end."""
    if along == "y":
        put(b, level, (x - width / 2, y, 0), (x + width / 2, y + length, 0.5), "fabric")
        hy = y + length - 0.08 if head_at == "+" else y
        put(b, level, (x - width / 2, hy, 0.5), (x + width / 2, hy + 0.08, 1.05), "furn_wood", False)
    else:
        put(b, level, (x, y - width / 2, 0), (x + length, y + width / 2, 0.5), "fabric")
        hx = x + length - 0.08 if head_at == "+" else x
        put(b, level, (hx, y - width / 2, 0.5), (hx + 0.08, y + width / 2, 1.05), "furn_wood", False)


def living_room(b, level, r):
    put(b, level, (r.x0 + 0.1, (r.y0 + r.y1) / 2 - 1.0, 0), (r.x0 + 1.0, (r.y0 + r.y1) / 2 + 1.0, 0.45), "fabric")
    put(b, level, (r.x0 + 0.1, (r.y0 + r.y1) / 2 - 1.0, 0.45), (r.x0 + 0.35, (r.y0 + r.y1) / 2 + 1.0, 0.85), "fabric", False)
    put(b, level, (r.x0 + 1.5, (r.y0 + r.y1) / 2 - 0.55, 0), (r.x0 + 2.1, (r.y0 + r.y1) / 2 + 0.55, 0.42), "furn_wood")
    put(b, level, (r.x1 - 0.5, (r.y0 + r.y1) / 2 - 0.8, 0), (r.x1 - 0.05, (r.y0 + r.y1) / 2 + 0.8, 0.55), "furn_wood")
    put(b, level, (r.x1 - 0.12, (r.y0 + r.y1) / 2 - 0.55, 0.55), (r.x1 - 0.06, (r.y0 + r.y1) / 2 + 0.55, 1.2), "appliance", False)


def kitchen(b, level, r):
    put(b, level, (r.x0, r.y1 - 0.62, 0), (min(r.x0 + 3.2, r.x1), r.y1, 0.88), "counter")
    put(b, level, (r.x0, r.y1 - 0.64, 0.88), (min(r.x0 + 3.2, r.x1), r.y1, 0.92), "furn_wood", False)
    put(b, level, (r.x0 + 1.0, r.y1 - 0.6, 0.92), (r.x0 + 1.6, r.y1 - 0.05, 0.96), "appliance", False)
    put(b, level, (min(r.x0 + 3.3, r.x1 - 0.8), r.y1 - 0.72, 0), (min(r.x0 + 4.1, r.x1), r.y1, 1.8), "appliance")
    tx, ty = (r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2 - 0.4
    put(b, level, (tx - 0.8, ty - 0.45, 0.72), (tx + 0.8, ty + 0.45, 0.76), "furn_wood")
    for cx, cy in ((tx - 0.45, ty - 0.75), (tx + 0.45, ty - 0.75), (tx - 0.45, ty + 0.75), (tx + 0.45, ty + 0.75)):
        put(b, level, (cx - 0.2, cy - 0.2, 0.42), (cx + 0.2, cy + 0.2, 0.46), "furn_wood")
        put(b, level, (cx - 0.2, cy - 0.2 if cy < ty else cy + 0.16, 0.46), (cx + 0.2, cy - 0.16 if cy < ty else cy + 0.2, 0.9), "furn_wood", False)


def bedroom(b, level, r, size=1.5):
    bed(b, level, r.x1 - 1.2 if (r.x1 - r.x0) > 3.6 else (r.x0 + r.x1) / 2, r.y1 - 2.2, "y", size, 2.0, "+")
    put(b, level, (r.x0 + 0.1, r.y0 + 0.1, 0), (r.x0 + 1.5, r.y0 + 0.65, 2.0), "furn_wood")


def bathroom(b, level, r):
    put(b, level, (r.x1 - 1.7, r.y1 - 0.75, 0), (r.x1, r.y1, 0.55), "appliance")
    put(b, level, (r.x0 + 0.05, r.y0 + 0.05, 0), (r.x0 + 0.45, r.y0 + 0.7, 0.42), "appliance")
    put(b, level, (r.x0 + 0.05, r.y0 + 0.05, 0.42), (r.x0 + 0.35, r.y0 + 0.25, 0.8), "appliance", False)
    put(b, level, (r.x0 + 0.9, r.y0 + 0.05, 0), (r.x0 + 1.8, r.y0 + 0.55, 0.85), "counter")


# ---- blueprints ------------------------------------------------------------------------------------------------------------------------

def twostorey_a(seed, mirror=False, ridge="x", cladding=("siding", "brick", "stucco"), roof="gable", wx=1.0):
    """A two-storey suburban house: central hall, living room and kitchen on one side, den on the other, four bedrooms upstairs.
    wx stretches it sideways (1.0 is 10 m wide, 1.45 a big estate house); roof is "gable" (ridge along x or y) or "hip"."""
    b = Building("twostorey", seed, cell_scale=1.0 + 0.5 * (wx - 1.0))
    t = T
    xs = [t, 3.8 * wx, 3.8 * wx + 1.6, 3.8 * wx + 2.8, 3.8 * wx + 2.8 + 3.25 * wx]          # inner column lines
    W = xs[4] + t
    ys = [t, 4.7, 5.0, 9.5 - t]
    g = b.add_level([
        Room("living", "living", xs[0], ys[0], xs[1], ys[2]),
        Room("kitchen", "kitchen", xs[0], ys[2], xs[1], ys[3], "floor_tiles"),
        Room("hall", "hall", xs[1], ys[0], xs[2], ys[3]),
        Room("den", "living", xs[2], ys[0], xs[4], ys[1]),
        Room("stairs", "stairs", xs[2], ys[1], xs[3], ys[3], ceiling=False),
        Room("utility", "utility", xs[3], ys[1], xs[4], ys[3], "floor_tiles"),
    ])
    u = b.add_level([
        Room("master", "bedroom", xs[0], ys[0], xs[1], ys[2]),
        Room("bed2", "bedroom", xs[0], ys[2], xs[1], ys[3]),
        Room("landing", "hall", xs[1], ys[0], xs[3], ys[1]),
        Room("corridor", "hall", xs[1], ys[1], xs[2], ys[3]),
        Room("void", "stairs", xs[2], ys[1], xs[3], ys[3], void=True),
        Room("bed3", "bedroom", xs[3], ys[0], xs[4], ys[1]),
        Room("bath", "bath", xs[3], ys[1], xs[4], ys[3], "floor_tiles"),
    ])
    door_x = (xs[1] + xs[2]) / 2
    b.ext_door(g, "hall", "S", door_x, 1.0, main=True)
    b.connect(g, "hall", "living", 2.7, 1.5)
    b.connect(g, "hall", "kitchen", 7.2, 1.0)
    b.connect(g, "hall", "den", 2.4, 1.0)
    b.connect(g, "hall", "stairs", 8.7, 0.9)
    b.connect(g, "den", "utility", (xs[3] + xs[4]) / 2, 0.9)           # not from the stair room: its floor under the flight cannot be walked
    b.connect(u, "landing", "master", 2.6, 0.9)                        # (it was named for the corridor, which only touches the master bedroom by 0.3 m: no door was cut)
    b.connect(u, "corridor", "bed2", 7.2, 0.9)
    b.connect(u, "landing", "bed3", 2.4, 0.9)
    b.connect(u, "bath", "bed3", (xs[3] + xs[4]) / 2, 0.9)
    b.connect(u, "landing", "void", (xs[2] + xs[3]) / 2, 0.9)          # the top of the flight: you step off onto the landing
    b.connect(u, "landing", "corridor", (xs[1] + xs[2]) / 2, 0.9)      # and the corridor to the back bedroom starts there
    b.build_walls()
    b.build_floors()
    b.stairs(g, "stairs", "-y")
    for k, lv in enumerate(b.levels):
        for r in lv["rooms"]:
            {"living": lambda: living_room(b, k, r), "kitchen": lambda: kitchen(b, k, r), "bedroom": lambda: bedroom(b, k, r),
             "bath": lambda: bathroom(b, k, r)}.get(r.kind, lambda: None)()
    porch(b, door_x, width=3.4 + 0.5 * (wx - 1.0))
    if roof == "hip":
        b.roof_hip(0.0, W, 0.0, 9.5, b.levels[1]["ceil"], pitch=0.4, overhang=0.6)
    else:
        b.roof_gable(0.0, W, 0.0, 9.5, b.levels[1]["ceil"], ridge)
    b.facade(1, "S", width=1.2, head=2.0)
    top1 = b.levels[1]["ceil"]
    if roof == "hip":
        chimney(b, W * 0.72, 4.75, top1 - 0.2, top1 + 0.5 * min(W, 9.5) * 0.4 + 0.9)
    elif ridge == "x":
        chimney(b, W * 0.2, 4.75, top1 - 0.2, top1 + 4.75 * 0.45 + 0.9)
    else:
        chimney(b, W * 0.5, 7.0, top1 - 0.2, top1 + (W * 0.5) * 0.45 + 0.9)
    b.roof_kind = "shingles"
    b.walls_allowed = list(cladding)
    return b


def balcony(b, x0, x1, level, depth=1.3):
    """A slab with a railing standing out from the front wall at the given storey (for show, you cannot step onto it)."""
    zf = b.levels[level]["floor"]
    for part in (b.ext, b.lod):
        part.box((x0, -depth, zf - 0.22), (x1, 0.0, zf - 0.02), "trim", 0.5)
    b.ext.box((x0, -depth, zf), (x1, -depth + 0.05, zf + 1.0), "trim", 0.5)
    b.ext.box((x0, -depth, zf), (x0 + 0.05, 0.0, zf + 1.0), "trim", 0.5)
    b.ext.box((x1 - 0.05, -depth, zf), (x1, 0.0, zf + 1.0), "trim", 0.5)
    b.extra_min_z = max(b.extra_min_z, depth)


def sign_board(b, x0, x1, z0, z1, y_front=-0.03, depth=0.12):
    """A flat sign board standing proud of the front wall (painted in the building's accent colour)."""
    for part in (b.ext, b.lod):
        part.box((x0, y_front - depth, z0), (x1, y_front, z1), "sign", 0.5)


def apartment(seed, storeys=3, length=22.0, depth=12.6, mirror=False, walls=("brick", "factory_brick", "stucco", "concrete_wall")):
    """A walk-up block: a central hall with two stair shafts (flights alternate), a flat on each side of it on every floor."""
    b = Building("apartment", seed, cell_scale=2.4)
    t = T
    L, D = length, depth
    xc = L / 2
    xw, xe = xc - 1.5, xc + 1.5
    ya, yb = 4.4, 8.9
    y_mid = 6.3
    Dt = D - t
    for k in range(storeys):
        rooms = []
        # the core
        rooms.append(Room("hall_f", "hall", xw, t, xe, ya, "floor_tiles"))
        rooms.append(Room("hall_b", "hall", xw, yb, xe, Dt, "floor_tiles"))
        west_start = (k % 2 == 0)           # a flight starts in the west shaft on even floors, the east shaft on odd ones
        for name, x0, x1, side_w in (("stairsW", xw, xc, True), ("stairsE", xc, xe, False)):
            starts = (k < storeys - 1) and (side_w == west_start)
            arrives = (k > 0) and (side_w == (not west_start))        # the previous floor's flight arrives here
            if starts:
                rooms.append(Room(name, "stairs", x0, ya, x1, yb, "floor_tiles", ceiling=False))
            elif arrives:
                rooms.append(Room(name, "stairs", x0, ya, x1, yb, void=True))
            else:
                rooms.append(Room(name, "closet", x0, ya, x1, yb, "floor_tiles"))
        # the flats
        for sd, x0, x1 in (("W", t, xw), ("E", xe, L - t)):
            rooms.append(Room("living" + sd, "living", x0, t, x1, y_mid))
            bath_w = 2.6
            if sd == "W":
                rooms.append(Room("bath" + sd, "bath", x0, y_mid, x0 + bath_w, Dt, "floor_tiles"))
                rooms.append(Room("bed" + sd, "bedroom", x0 + bath_w, y_mid, x1, Dt))
            else:
                rooms.append(Room("bed" + sd, "bedroom", x0, y_mid, x1 - bath_w, Dt))
                rooms.append(Room("bath" + sd, "bath", x1 - bath_w, y_mid, x1, Dt, "floor_tiles"))
        b.add_level(rooms)
    for k in range(storeys):
        for sd, xs in (("W", xw), ("E", xe)):
            b.connect(k, "living" + sd, "hall_f", 2.3, 0.95)
            b.connect(k, "bed" + sd, "hall_b", (yb + Dt) / 2, 0.95)
            b.connect(k, "living" + sd, "bed" + sd, (xw - 1.6) if sd == "W" else (xe + 1.6), 0.9)
            b.connect(k, "living" + sd, "bath" + sd, (t + 1.3) if sd == "W" else (L - t - 1.3), 0.8)
        west_start = (k % 2 == 0)
        if k < storeys - 1:
            if west_start:
                b.connect(k, "hall_f", "stairsW", (xw + xc) / 2, 1.1)
            else:
                b.connect(k, "hall_b", "stairsE", (xc + xe) / 2, 1.1)
        if k > 0:
            if west_start:                           # the previous (odd) floor's flight came up the east shaft, arriving at the front
                b.connect(k, "hall_f", "stairsE", (xc + xe) / 2, 1.1)
            else:
                b.connect(k, "hall_b", "stairsW", (xw + xc) / 2, 1.1)
        for name, x0, x1, side_w in (("stairsW", xw, xc, True), ("stairsE", xc, xe, False)):
            starts = (k < storeys - 1) and (side_w == west_start)
            arrives = (k > 0) and (side_w == (not west_start))
            if not starts and not arrives:           # the shaft with no flight on this floor is a cupboard, with a door from the front hall
                b.connect(k, "hall_f", name, (x0 + x1) / 2, 0.9)
    b.ext_door(0, "hall_f", "S", xc, 1.5, main=True)
    b.build_walls()
    b.build_floors()
    for k in range(storeys - 1):
        if k % 2 == 0:
            b.stairs(k, "stairsW", "+y")
        else:
            b.stairs(k, "stairsE", "-y")
    for k, lv in enumerate(b.levels):
        for r in lv["rooms"]:
            {"living": lambda: living_room(b, k, r), "bedroom": lambda: bedroom(b, k, r), "bath": lambda: bathroom(b, k, r)}.get(r.kind, lambda: None)()
    top = b.levels[-1]["ceil"]
    b.roof_flat(0.0, L, 0.0, D, top, 0.8)
    for k in range(1, storeys):
        for x0 in (t + 1.2, xe + 1.2):
            balcony(b, x0, x0 + 3.4, k)
    b.awning(xc - 1.8, xc + 1.8, 0.0, 1.6, b.levels[0]["ceil"] - 0.2, b.levels[0]["ceil"] - 0.55)
    b.roof_kind = "shingles"
    b.walls_allowed = list(walls)
    b.porch = False
    return b


def shop(seed, width=8.0, depth=14.0, party=True, walls=("brick", "factory_brick", "stucco", "concrete_wall"), door_at=0.0):
    """A downtown shop with a flat above: storefront with a door and big windows, an awning and a sign; sales floor and storeroom below."""
    b = Building("shop", seed, cell_scale=1.6)
    t = T
    W, D = width, depth
    Wt, Dt = W - t, D - t
    ys = 8.8
    stair_w = 1.3
    g = b.add_level([
        Room("shop", "shop", t, t, Wt, ys, "floor_checker"),
        Room("store", "store", t, ys, Wt - stair_w, Dt, "floor_concrete"),
        Room("stairs", "stairs", Wt - stair_w, ys, Wt, Dt, "floor_concrete", ceiling=False),
    ])
    u = b.add_level([
        Room("living", "living", t, t, Wt, ys),
        Room("bed", "bedroom", t, ys, Wt - stair_w, Dt),
        Room("void", "stairs", Wt - stair_w, ys, Wt, Dt, void=True),
    ])
    dx = W / 2 + door_at
    b.ext_door(g, "shop", "S", dx, 1.15, main=True)
    b.connect(g, "shop", "store", (t + Wt - stair_w) / 2, 1.1)
    b.connect(g, "store", "stairs", (ys + Dt) / 2 + 1.0, 0.9)
    b.connect(u, "living", "bed", (t + Wt - stair_w) / 2, 0.9)
    b.connect(u, "living", "void", Wt - stair_w / 2, 0.9)
    b.facade(g, "S", mode="storefront", margin=0.35, sill=0.45, head=2.6)
    b.facade(g, "N", mode="none")
    b.facade(u, "S", width=1.3, gap=1.0, margin=0.8)
    if party:
        for k in (g, u):
            b.facade(k, "W", mode="none")
            b.facade(k, "E", mode="none")
    b.build_walls()
    b.build_floors()
    b.stairs(g, "stairs", "-y")
    # the shop: a counter at the back, shelves down both sides, a display table
    door_c = (t + Wt - stair_w) / 2                                 # the doorway to the storeroom: the counter stands beside it, not in front
    b.put(g, (door_c + 1.4, ys - 1.0, 0), (min(door_c + 3.6, Wt - 0.6), ys - 0.3, 1.05), "counter")
    b.put(g, (t + 0.05, 1.2, 0), (t + 0.5, ys - 2.0, 1.9), "furn_wood")
    b.put(g, (Wt - 0.5, 1.2, 0), (Wt - 0.05, ys - 2.0, 1.9), "furn_wood")
    b.put(g, (W / 2 - 0.9, 3.0, 0), (W / 2 + 0.9, 4.2, 0.85), "furn_wood")
    # the storeroom
    b.put(g, (t + 0.1, ys + 0.1, 0), (t + 2.4, ys + 0.8, 1.6), "metal")
    b.put(g, (t + 0.1, Dt - 1.0, 0), (Wt - stair_w - 0.2, Dt - 0.1, 2.0), "metal")
    living_room(b, u, b.room(u, "living"))
    bedroom(b, u, b.room(u, "bed"))
    top = b.levels[-1]["ceil"]
    b.roof_flat(0.0, W, 0.0, D, top, 0.9)
    gz = b.levels[0]["ceil"]
    b.awning(0.5, W - 0.5, 0.0, 1.4, gz - 0.05, gz - 0.55)
    sign_board(b, 0.7, W - 0.7, gz + 0.1, gz + 0.8)
    b.roof_kind = "shingles"
    b.walls_allowed = list(walls)
    return b


def roll_up_door(b, x0, x1, height, level=0):
    """A roll-up door lowered to `height` inside an opening in the front wall (it blocks the way if it comes down far enough)."""
    z0 = b.levels[level]["floor"]
    b.ext.box((x0 + 0.04, 0.02, z0), (x1 - 0.04, 0.09, z0 + height), "garage_door", 0.6)
    b.lod.box((x0, -0.02, z0), (x1, 0.02, z0 + height), "garage_door", 1.0)
    if height > 1.1:
        b.solid.add((x0, 0.0, z0), (x1, T, z0 + height))


def stools(b, level, xs, y, height=0.72):
    for x in xs:
        b.put(level, (x - 0.17, y - 0.17, 0), (x + 0.17, y + 0.17, height), "furn_wood")


def booth(b, level, x, y, along="y", length=2.8):
    """A diner booth: two benches facing each other across a table, the long way along y or x."""
    if along == "y":
        b.put(level, (x - 0.9, y, 0), (x + 0.9, y + 0.5, 0.5), "fabric")
        b.put(level, (x - 0.9, y, 0.5), (x + 0.9, y + 0.1, 1.05), "fabric", False)
        b.put(level, (x - 0.7, y + 0.8, 0), (x + 0.7, y + length - 0.8, 0.75), "furn_wood")
        b.put(level, (x - 0.9, y + length - 0.5, 0), (x + 0.9, y + length, 0.5), "fabric")
        b.put(level, (x - 0.9, y + length - 0.1, 0.5), (x + 0.9, y + length, 1.05), "fabric", False)


def bungalow_a(seed, mirror=False, cladding=("siding", "brick", "stucco")):
    """A hip-roofed cottage with a deep porch: living room and kitchen on one side of a short hall, two bedrooms and a bath on the other."""
    b = Building("bungalow", seed)
    t = T
    W, D = 10.8, 8.6
    Wt, Dt = W - t, D - t
    hx0, hx1 = 5.0, 6.2
    g = b.add_level([
        Room("living", "living", t, t, hx0, 4.8),
        Room("kitchen", "kitchen", t, 4.8, hx0, Dt, "floor_tiles"),
        Room("hall", "hall", hx0, t, hx1, Dt),
        Room("bed1", "bedroom", hx1, t, Wt, 3.9),
        Room("bath", "bath", hx1, 3.9, Wt, 5.6, "floor_tiles"),
        Room("bed2", "bedroom", hx1, 5.6, Wt, Dt),
    ])
    door_x = (hx0 + hx1) / 2
    b.ext_door(g, "hall", "S", door_x, 1.0, main=True)
    b.connect(g, "hall", "living", 2.6, 1.5)
    b.connect(g, "hall", "kitchen", 6.7, 1.0)
    b.connect(g, "hall", "bed1", 2.2, 0.9)
    b.connect(g, "hall", "bath", 4.75, 0.8)
    b.connect(g, "hall", "bed2", 6.9, 0.9)
    b.facade(g, "N", width=1.1, margin=0.7)
    b.build_walls()
    b.build_floors()
    for r in b.levels[0]["rooms"]:
        {"living": lambda: living_room(b, 0, r), "kitchen": lambda: kitchen(b, 0, r), "bedroom": lambda: bedroom(b, 0, r),
         "bath": lambda: bathroom(b, 0, r)}.get(r.kind, lambda: None)()
    porch(b, door_x, depth=2.3, width=4.2)
    b.roof_hip(0.0, W, 0.0, D, b.levels[0]["ceil"], pitch=0.42, overhang=0.6)
    top0 = b.levels[0]["ceil"]
    chimney(b, W * 0.68, 4.3, top0 - 0.1, top0 + 0.42 * 2.9 + 0.8)
    b.roof_kind = "shingles"
    b.walls_allowed = list(cladding)
    return b


def bungalow_b(seed, mirror=False, cladding=("siding", "stucco")):
    """A narrow front-gabled cottage: the front door opens into the living room, bedrooms and a kitchen behind."""
    b = Building("bungalow", seed)
    t = T
    W, D = 8.4, 11.4
    Wt, Dt = W - t, D - t
    hx0, hx1 = 3.1, 4.3
    g = b.add_level([
        Room("living", "living", t, t, Wt, 4.6),
        Room("hall", "hall", hx0, 4.6, hx1, Dt),
        Room("kitchen", "kitchen", t, 4.6, hx0, 7.4, "floor_tiles"),
        Room("bed1", "bedroom", t, 7.4, hx0, Dt),
        Room("bath", "bath", hx1, 4.6, Wt, 6.4, "floor_tiles"),
        Room("bed2", "bedroom", hx1, 6.4, Wt, Dt),
    ])
    door_x = 6.2
    b.ext_door(g, "living", "S", door_x, 1.0, main=True)
    b.connect(g, "living", "hall", 3.7, 0.9)
    b.connect(g, "hall", "kitchen", 5.9, 0.9)
    b.connect(g, "hall", "bed1", 9.0, 0.9)
    b.connect(g, "hall", "bath", 5.4, 0.8)
    b.connect(g, "hall", "bed2", 9.0, 0.9)
    b.facade(g, "S", width=1.2, margin=0.5, gap=0.8)
    b.build_walls()
    b.build_floors()
    for r in b.levels[0]["rooms"]:
        {"living": lambda: living_room(b, 0, r), "kitchen": lambda: kitchen(b, 0, r), "bedroom": lambda: bedroom(b, 0, r, 1.4),
         "bath": lambda: bathroom(b, 0, r)}.get(r.kind, lambda: None)()
    porch(b, door_x, depth=1.8, width=2.8)
    b.roof_gable(0.0, W, 0.0, D, b.levels[0]["ceil"], "y", pitch=0.6)
    top0 = b.levels[0]["ceil"]
    chimney(b, W * 0.5, 7.2, top0 - 0.1, top0 + 0.6 * W * 0.5 + 0.8)
    b.roof_kind = "shingles"
    b.walls_allowed = list(cladding)
    return b


def diner(seed, width=13.0, depth=9.0, walls=("brick", "stucco", "concrete_wall", "cladding")):
    """A corner diner: dining room with booths along the windows and a counter with stools, kitchen and toilets behind."""
    b = Building("diner", seed, cell_scale=1.3)
    t = T
    W, D = width, depth
    Wt, Dt = W - t, D - t
    yk = 6.2
    kx = W - 4.2
    g = b.add_level([
        Room("dining", "dining", t, t, Wt, yk, "floor_checker"),
        Room("kitchen", "kitchen_c", t, yk, kx, Dt, "floor_tiles"),
        Room("toilets", "bath", kx, yk, Wt, Dt, "floor_tiles"),
    ])
    b.ext_door(g, "dining", "S", 2.2, 1.15, main=True)
    b.connect(g, "dining", "kitchen", 4.5, 1.2)
    b.connect(g, "dining", "toilets", (kx + Wt) / 2, 0.9)
    b.facade(g, "S", mode="storefront", margin=0.4, sill=0.6, head=2.4)
    b.facade(g, "E", width=2.0, sill=0.7, head=2.3, gap=0.9, margin=0.6)
    b.facade(g, "W", width=1.8, sill=0.7, head=2.3, gap=0.9, margin=0.6)
    b.facade(g, "N", mode="none")
    b.build_walls()
    b.build_floors()
    # booths along the front windows, a counter and stools in the middle, the kitchen line behind
    for x in (5.2, 7.6, 10.0):
        b.put(g, (x - 0.9, 0.35, 0), (x + 0.9, 0.85, 0.5), "fabric")
        b.put(g, (x - 0.7, 1.15, 0), (x + 0.7, 1.95, 0.75), "furn_wood")
        b.put(g, (x - 0.9, 2.25, 0), (x + 0.9, 2.75, 0.5), "fabric")
    b.put(g, (3.2, 4.3, 0), (W - 3.2, 5.0, 1.05), "counter")
    stools(b, g, [3.8 + i * 1.1 for i in range(int((W - 7.6) // 1.1) + 1)], 3.8)
    k = b.room(g, "kitchen")
    kitchen(b, g, k)
    bathroom(b, g, b.room(g, "toilets"))
    top = b.levels[0]["ceil"]
    b.roof_flat(0.0, W, 0.0, D, top, 0.9)
    b.awning(0.4, W - 0.4, 0.0, 1.2, top - 0.1, top - 0.5)
    sign_board(b, 1.0, W - 1.0, top + 0.15, top + 0.8)
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    return b


def strip_mall(seed, units=4, unit_w=8.5, depth=13.5, walls=("brick", "stucco", "concrete_wall", "cladding")):
    """A strip of shops under one flat roof and one canopy: each unit has a storefront, a sales room and a storeroom."""
    b = Building("strip", seed, cell_scale=2.0)
    t = T
    W = units * unit_w + 2 * t
    D = depth
    Wt, Dt = W - t, D - t
    ys = 8.8
    rooms = []
    for i in range(units):
        x0 = t + i * unit_w
        x1 = Wt if i == units - 1 else t + (i + 1) * unit_w
        rooms.append(Room("shop%d" % i, "shop", x0, t, x1, ys, "floor_checker"))
        rooms.append(Room("store%d" % i, "store", x0, ys, x1, Dt, "floor_concrete"))
    g = b.add_level(rooms, ceiling=3.2)
    piers = []
    for i in range(units):
        x0 = t + i * unit_w
        x1 = Wt if i == units - 1 else t + (i + 1) * unit_w
        cx = (x0 + x1) / 2
        b.ext_door(g, "shop%d" % i, "S", cx - 1.2, 1.15, main=(i == 0))
        b.connect(g, "shop%d" % i, "store%d" % i, cx + 1.0, 1.1)
        if i > 0:
            piers.append(x0 - PT / 2)
    b.facade(g, "S", mode="storefront", margin=0.35, sill=0.5, head=2.7, piers=piers)
    b.facade(g, "N", mode="none")
    b.facade(g, "W", mode="none")
    b.facade(g, "E", mode="none")
    b.build_walls()
    b.build_floors()
    top = b.levels[0]["ceil"]
    for i in range(units):
        x0 = t + i * unit_w
        x1 = Wt if i == units - 1 else t + (i + 1) * unit_w
        b.put(g, (x0 + 0.3, ys - 1.0, 0), (x0 + 2.9, ys - 0.3, 1.05), "counter")
        b.put(g, (x0 + 0.05, 1.4, 0), (x0 + 0.5, ys - 2.2, 1.9), "furn_wood")
        b.put(g, (x1 - 0.5, 1.4, 0), (x1 - 0.05, ys - 2.2, 1.9), "furn_wood")
        b.put(g, (x0 + 0.1, ys + 0.1, 0), (x0 + 2.4, ys + 0.8, 1.6), "metal")
        b.put(g, (x0 + 0.1, Dt - 1.0, 0), (x1 - 0.2, Dt - 0.1, 2.0), "metal")
    b.roof_flat(0.0, W, 0.0, D, top, 1.1)
    b.awning(0.3, W - 0.3, 0.0, 2.2, top - 0.1, top - 0.55)
    for i in range(units):
        x0 = t + i * unit_w
        sign_board(b, x0 + 0.9, x0 + unit_w - 0.9, top + 0.15, top + 0.9)
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    return b


def supermarket(seed, width=36.0, depth=26.0, walls=("brick", "concrete_wall", "stucco", "cladding")):
    """A big-box supermarket: one sales floor with rows of shelving and tills by the entrance, stock and an office behind."""
    b = Building("supermarket", seed, cell_scale=3.0)
    t = T
    W, D = width, depth
    Wt, Dt = W - t, D - t
    ys = 19.0
    ox = Wt - 11.0
    g = b.add_level([
        Room("sales", "sales", t, t, Wt, ys, "floor_checker"),
        Room("stock", "store", t, ys, ox, Dt, "floor_concrete"),
        Room("office", "office", ox, ys, Wt, Dt, "floor_tiles"),
    ], ceiling=4.4)
    b.ext_door(g, "sales", "S", W / 2 - 5.0, 2.6, main=True, head=2.6)
    b.connect(g, "sales", "stock", 10.0, 2.2, head=2.6)
    b.connect(g, "sales", "office", ox + 5.0, 1.0)
    b.connect(g, "stock", "office", 0, 0) if False else None
    b.facade(g, "S", mode="storefront", margin=0.6, sill=0.3, head=3.2)
    b.facade(g, "E", mode="none")
    b.facade(g, "W", mode="none")
    b.facade(g, "N", mode="none")
    b.build_walls()
    b.build_floors()
    for y in (6.2, 9.2, 12.2, 15.2):
        b.put(g, (3.5, y, 0), (15.5, y + 0.9, 1.9), "metal")
        b.put(g, (19.5, y, 0), (Wt - 3.5, y + 0.9, 1.9), "metal")
    for x in (3.0, 5.2, 7.4):                                   # the tills
        b.put(g, (x, 2.4, 0), (x + 1.8, 3.1, 0.95), "counter")
    b.put(g, (Wt - 0.7, 6.0, 0), (Wt - 0.1, 17.0, 2.1), "metal")      # chillers along the east wall
    b.put(g, (t + 0.1, 8.0, 0), (t + 0.8, 17.0, 2.1), "metal")        # and the west one
    b.put(g, (t + 0.1, ys + 0.2, 0), (7.8, ys + 1.4, 2.4), "metal")                # the stock room's front shelves leave the doorway (at 10) clear
    b.put(g, (12.2, ys + 0.2, 0), (ox - 0.2, ys + 1.4, 2.4), "metal")
    b.put(g, (t + 0.1, Dt - 1.6, 0), (ox - 0.2, Dt - 0.1, 2.4), "metal")
    for dx in (0.6, 2.2):
        b.put(g, (ox + dx + 0.2, ys + 1.4, 0), (ox + dx + 1.4, ys + 2.4, 0.76), "furn_wood")
    top = b.levels[0]["ceil"]
    b.roof_flat(0.0, W, 0.0, D, top, 1.2)
    b.awning(1.0, W - 1.0, 0.0, 2.4, top - 0.1, top - 0.6)
    sign_board(b, 3.0, W - 3.0, top + 0.2, top + 1.0)
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    return b


def warehouse(seed, width=30.0, depth=48.0, bays=(14.0, 20.0, 26.0), closed=(1.0, 0.0, 0.6), pitch=0.13, office_w=8.0, ceiling=6.0, office_side="W",
              walls=("metal_wall", "concrete_wall", "cladding")):
    """A big shed: a front strip with an office and loading bays (roll-up doors, some down, some up), and one huge hall behind with racking."""
    b = Building("warehouse", seed, cell_scale=4.0)
    t = T
    W, D = width, depth
    Wt, Dt = W - t, D - t
    yb = 6.4
    if office_side == "W":
        office = Room("office", "office", t, t, office_w, yb, "floor_tiles")
        bay = Room("bay", "bay", office_w, t, Wt, yb, "floor_concrete")
        door_at = office_w / 2 + 0.2
    else:
        office = Room("office", "office", W - office_w, t, Wt, yb, "floor_tiles")
        bay = Room("bay", "bay", t, t, W - office_w, yb, "floor_concrete")
        door_at = W - office_w / 2 - 0.2
    g = b.add_level([office, bay, Room("hall", "hall_big", t, yb, Wt, Dt, "floor_concrete")], ceiling=ceiling)
    b.ext_door(g, "office", "S", door_at, 1.0, main=True)
    for x in bays:
        b.ext_door(g, "bay", "S", x, 4.0, head=4.4)
    b.connect(g, "office", "bay", yb / 2, 1.0)
    b.connect(g, "office", "hall", door_at - 1.5, 1.0)
    bay_mid = (bay.x0 + bay.x1) / 2
    b.connect(g, "bay", "hall", bay_mid, min(8.0, bay.x1 - bay.x0 - 2.0), head=4.4)
    only = (office.x0, office.x1)
    b.facade(g, "S", only=only, width=1.2, sill=1.0, head=2.0, gap=1.2, margin=0.9)
    for side in ("E", "W"):
        b.facade(g, side, width=2.2, sill=4.0, head=5.2, gap=2.6, margin=2.0)
    b.facade(g, "N", mode="none")
    b.build_walls()
    b.build_floors()
    top = b.levels[0]["ceil"]
    for x, frac in zip(bays, closed):
        if frac > 0.0:
            roll_up_door(b, x - 2.0, x + 2.0, 4.4 * frac)
    # racking down the hall, pallets and crates, a desk in the office
    rng = b.rng
    for x in range(5, int(W - 6), 6):
        for y0, y1 in ((10.0, 24.0), (28.0, D - 6.0)):
            b.put(g, (x, y0, 0), (x + 1.0, y1, 3.4), "metal")
    for k in range(10):
        x = rng.uniform(3.0, W - 4.0)
        y = rng.uniform(yb + 1.0, 9.5)
        b.put(g, (x, y, 0), (x + 1.2, y + 1.2, rng.uniform(0.8, 1.4)), "furn_wood")
    o = office
    b.put(g, (o.x0 + 0.3, o.y0 + 2.6, 0), (o.x0 + 1.9, o.y0 + 3.4, 0.76), "furn_wood")
    b.put(g, (o.x1 - 0.55, o.y0 + 0.6, 0), (o.x1 - 0.1, o.y1 - 0.6, 1.9), "furn_wood")
    b.roof_gable(0.0, W, 0.0, D, top, "y", pitch=pitch, oh_len=(0.5, 0.5), oh_span=(0.35, 0.35))
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    return b


def church(seed, mirror=False, walls=("siding", "stucco", "brick")):
    """A village church: a bell tower and two vestries across the front, a long nave with pews and a raised chancel behind them."""
    b = Building("church", seed, cell_scale=2.0)
    t = T
    W, D = 11.6, 27.0
    Wt, Dt = W - t, D - t
    xa, xb = 3.3, 8.3
    yf = 5.0
    g = b.add_level([
        Room("vest_w", "utility", t, t, xa, yf),
        Room("tower0", "hall", xa, t, xb, yf),
        Room("vest_e", "utility", xb, t, Wt, yf),
        Room("nave", "nave", t, yf, Wt, Dt, "floor_wood", ceiling=False),
    ], ceiling=5.2)
    u = b.add_level([Room("belfry", "belfry", xa, t, xb, yf)], ceiling=3.6)
    b.ext_door(g, "tower0", "S", (xa + xb) / 2, 1.8, main=True, head=2.8)
    b.connect(g, "tower0", "nave", (xa + xb) / 2, 2.0, head=2.8)
    b.connect(g, "tower0", "vest_w", 2.6, 0.9)
    b.connect(g, "tower0", "vest_e", 2.6, 0.9)
    b.facade(g, "S", width=1.0, sill=1.0, head=2.1, margin=0.5, gap=0.6)
    b.facade(g, "N", width=2.2, sill=1.6, head=4.5, margin=3.0)
    for side in ("E", "W"):
        b.facade(g, side, width=1.1, sill=1.3, head=4.2, gap=1.8, margin=1.6)
    for side in ("S", "E", "W"):
        b.facade(u, side, width=1.7, sill=0.4, head=3.1, margin=0.5)
    b.facade(u, "N", mode="none")
    b.build_walls()
    b.build_floors()
    # pews either side of the aisle, the chancel step, the altar and a lectern
    nave = b.room(g, "nave")
    for i in range(10):
        y = nave.y0 + 2.2 + i * 1.55
        for x0, x1 in ((nave.x0 + 0.7, 4.4), (7.2, nave.x1 - 0.7)):
            b.put(g, (x0, y, 0), (x1, y + 0.5, 0.5), "furn_wood")
            b.put(g, (x0, y + 0.42, 0.5), (x1, y + 0.5, 1.0), "furn_wood", False)
    zf = b.levels[0]["floor"]
    b.put(g, (nave.x0, Dt - 4.2, 0), (Wt, Dt, 0.35), "furn_wood", False)
    b.walk.add((nave.x0, Dt - 4.2, zf - 0.1), (Wt, Dt, zf + 0.35))
    b.solid.add((nave.x0, Dt - 4.2, zf), (nave.x0 + 0.01, Dt, zf + 0.35))
    b.put(g, (4.9, Dt - 1.9, 0.35), (6.7, Dt - 1.1, 1.35), "furn_wood")
    b.put(g, (3.0, Dt - 3.0, 0.35), (3.6, Dt - 2.4, 1.25), "furn_wood")
    top0 = b.levels[0]["ceil"]
    # roofs: flat over the vestries, the nave's gable behind the tower, a steep spire on the tower
    b.roof_flat(0.0, xa, 0.0, yf, top0, 0.45)
    b.roof_flat(xb, W, 0.0, yf, top0, 0.45)
    b.roof_gable(0.0, W, yf, D, top0, "y", pitch=0.75, oh_len=(0.0, 0.5), oh_span=(0.45, 0.45))
    b.roof_hip(xa - t, xb + t, 0.0, yf + t, b.levels[1]["ceil"], pitch=2.2, overhang=0.3)
    b.roof_kind = "shingles"
    b.walls_allowed = list(walls)
    return b


def school(seed, classrooms=4, class_w=7.6, depth=11.6, gym_w=15.0, mirror=False, walls=("brick", "factory_brick", "stucco", "concrete_wall")):
    """A single-storey school: classrooms along the front, a corridor behind them, an entrance lobby and a gymnasium at the end."""
    b = Building("school", seed, cell_scale=2.0)
    t = T
    lobby_w = 8.0
    W = t + classrooms * class_w + lobby_w + gym_w + t
    D = depth
    Wt, Dt = W - t, D - t
    yc = 8.4
    rooms = []
    x = t
    centres = []
    for i in range(classrooms):
        rooms.append(Room("class%d" % i, "classroom", x, t, x + class_w, yc, "floor_tiles"))
        centres.append(x + class_w / 2)
        x += class_w
    lobby_x0 = x
    rooms.append(Room("lobby", "lobby", x, t, x + lobby_w, yc, "floor_checker"))
    x += lobby_w
    gym_x0 = x
    rooms.append(Room("corridor", "hall", t, yc, gym_x0, Dt, "floor_tiles"))
    rooms.append(Room("gym", "gym", gym_x0, t, Wt, Dt, "floor_wood"))
    g = b.add_level(rooms, ceiling=3.4)
    for i, cx in enumerate(centres):
        b.connect(g, "class%d" % i, "corridor", cx, 1.0)
    b.connect(g, "lobby", "corridor", lobby_x0 + lobby_w / 2, 2.0)
    b.connect(g, "gym", "corridor", (yc + Dt) / 2, 1.6)
    b.connect(g, "gym", "lobby", 4.2, 2.0)
    door_x = lobby_x0 + lobby_w / 2
    b.ext_door(g, "lobby", "S", door_x, 2.2, main=True)
    b.facade(g, "S", width=1.9, sill=0.9, head=2.4, gap=1.3, margin=0.9)
    b.facade(g, "N", width=1.2, sill=1.2, head=2.3, gap=2.0, margin=1.0)
    b.facade(g, "E", width=1.6, sill=2.0, head=3.0, gap=1.4, margin=1.0)
    b.build_walls()
    b.build_floors()
    for i, cx in enumerate(centres):
        r = b.room(g, "class%d" % i)
        for row in range(3):
            for col in range(3):
                dx = (col - 1) * 1.9
                b.put(g, (cx + dx - 0.5, 2.3 + row * 1.5, 0), (cx + dx + 0.5, 2.8 + row * 1.5, 0.72), "furn_wood")
        b.put(g, (cx - 1.0, yc - 1.4, 0), (cx + 1.0, yc - 0.7, 0.76), "furn_wood")
        b.put(g, (cx - 2.0, yc - 0.12, 0.9), (cx + 2.0, yc - 0.06, 1.9), "fabric", False)       # the board
    gym = b.room(g, "gym")
    b.put(g, (gym.x0 + 0.3, gym.y0 + 0.3, 0), (gym.x1 - 0.3, gym.y0 + 0.9, 0.45), "furn_wood")
    b.put(g, (gym.x0 + 0.3, gym.y1 - 0.9, 0), (gym.x1 - 0.3, gym.y1 - 0.3, 0.45), "furn_wood")
    top = b.levels[0]["ceil"]
    b.roof_flat(0.0, W, 0.0, D, top, 0.7)
    b.awning(lobby_x0 + 0.4, lobby_x0 + lobby_w - 0.4, 0.0, 3.0, top - 0.1, top - 0.6)
    sign_board(b, lobby_x0 + 0.8, lobby_x0 + lobby_w - 0.8, top + 0.12, top + 1.0)
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    return b


def barn(seed, width=14.0, depth=22.0, mirror=False, walls=("siding",)):
    """A timber barn: one tall open room under a steep gable roof, big doors at the front (one leaf slid aside), stalls down one side, hay."""
    b = Building("barn", seed, cell_scale=2.0)
    t = T
    W, D = width, depth
    Wt, Dt = W - t, D - t
    g = b.add_level([Room("barn", "barn", t, t, Wt, Dt, "floor_concrete", ceiling=False)], ceiling=4.4)
    door_x = W / 2
    b.ext_door(g, "barn", "S", door_x, 3.6, main=True, head=3.6)
    b.facade(g, "S", mode="none")
    for side in ("E", "W"):
        b.facade(g, side, width=0.8, sill=2.9, head=3.6, gap=3.2, margin=1.5)
    b.facade(g, "N", mode="none")
    b.build_walls()
    b.build_floors()
    # a door leaf slid across half the opening, standing proud of the front wall
    b.ext.box((door_x, -0.16, 0.0), (door_x + 1.9, -0.04, 3.55), "door", 0.6)
    b.lod.box((door_x, -0.16, 0.0), (door_x + 1.9, -0.02, 3.55), "door", 1.0)
    b.solid.add((door_x, -0.16, 0.0), (door_x + 1.9, 0.0, 3.55))
    b.main_door_x = door_x - 0.9                # the path to the door leads to the open half of the doorway
    # stalls along the west wall, bales along the east wall
    for i in range(4):
        y = 3.0 + i * 2.8
        b.put(g, (t, y, 0), (3.2, y + 0.1, 1.5), "furn_wood")
    for i in range(3):
        for j in range(2):
            b.put(g, (Wt - 1.0 - j * 0.0, 5.0 + i * 1.1, j * 0.5), (Wt - 0.1, 5.0 + i * 1.1 + 1.0, j * 0.5 + 0.5), "furn_wood")
    top = b.levels[0]["ceil"]
    b.roof_gable(0.0, W, 0.0, D, top, "y", pitch=0.62, oh_len=(0.5, 0.5), oh_span=(0.4, 0.4))
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    b.tint = "barn"
    return b


def cabin(seed, mirror=False, walls=("siding",)):
    """A small hunting/fishing cabin: one living-kitchen room, a bedroom and a bath, a covered porch, a steep roof."""
    b = Building("cabin", seed)
    t = T
    W, D = 8.2, 6.6
    Wt, Dt = W - t, D - t
    g = b.add_level([
        Room("main", "living", t, t, 5.2, Dt),
        Room("bed", "bedroom", 5.2, 3.3, Wt, Dt),
        Room("bath", "bath", 5.2, t, Wt, 3.3, "floor_tiles"),
    ])
    door_x = 2.6
    b.ext_door(g, "main", "S", door_x, 0.95, main=True)
    b.connect(g, "main", "bed", 4.6, 0.85)
    b.connect(g, "main", "bath", 1.8, 0.8)
    b.facade(g, "S", width=1.0, margin=0.5)
    b.build_walls()
    b.build_floors()
    living_room(b, g, b.room(g, "main"))
    kitchen(b, g, b.room(g, "main"))
    bedroom(b, g, b.room(g, "bed"), 1.4)
    bathroom(b, g, b.room(g, "bath"))
    porch(b, door_x, depth=2.0, width=3.6)
    b.roof_gable(0.0, W, 0.0, D, b.levels[0]["ceil"], "y", pitch=0.7, oh_len=(0.6, 0.5), oh_span=(0.5, 0.5))
    top0 = b.levels[0]["ceil"]
    chimney(b, W * 0.5, 4.8, top0 - 0.1, top0 + 0.7 * W * 0.5 + 0.8, 0.6)
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    b.tint = "log"
    return b


def petrol_station(seed, mirror=False, walls=("brick", "stucco", "concrete_wall")):
    """A petrol station: a small kiosk shop at the back, and in front of it a flat canopy on four columns over two pump islands."""
    b = Building("petrol", seed, cell_scale=1.4)
    t = T
    W, D = 9.0, 7.0
    Wt, Dt = W - t, D - t
    ys = 4.8
    g = b.add_level([
        Room("shop", "shop", t, t, Wt, ys, "floor_checker"),
        Room("store", "store", t, ys, 4.5, Dt, "floor_concrete"),
        Room("toilet", "bath", 4.5, ys, Wt, Dt, "floor_tiles"),
    ])
    b.ext_door(g, "shop", "S", 2.2, 1.15, main=True)
    b.connect(g, "shop", "store", 2.2, 1.0)
    b.connect(g, "shop", "toilet", 6.7, 0.9)
    b.facade(g, "S", mode="storefront", margin=0.4, sill=0.5, head=2.5)
    for side in ("E", "W", "N"):
        b.facade(g, side, mode="none")
    b.build_walls()
    b.build_floors()
    b.put(g, (Wt - 3.2, 0.5, 0), (Wt - 0.4, 1.2, 1.05), "counter")
    b.put(g, (t + 0.1, 1.2, 0), (t + 0.55, ys - 0.4, 1.9), "metal")
    b.put(g, (t + 0.1, ys + 0.2, 0), (4.3, ys + 0.9, 1.8), "metal")
    bathroom(b, g, b.room(g, "toilet"))
    top = b.levels[0]["ceil"]
    b.roof_flat(0.0, W, 0.0, D, top, 0.6)
    # the canopy: a slab on four columns in front of the kiosk, a bright band round its edge, two pump islands
    cx0, cx1, cy0, cy1, cz = -3.0, W + 8.0, -13.0, -3.5, 4.7
    for part in (b.ext, b.lod):
        part.box((cx0, cy0, cz), (cx1, cy1, cz + 0.45), "trim", 1.0)
        part.box((cx0 - 0.03, cy0 - 0.03, cz - 0.05), (cx1 + 0.03, cy0 + 0.1, cz + 0.5), "sign", 1.0)
        part.box((cx0 - 0.03, cy1 - 0.1, cz - 0.05), (cx1 + 0.03, cy1 + 0.03, cz + 0.5), "sign", 1.0)
    for px in (cx0 + 1.5, cx1 - 1.5):
        for py in (cy0 + 1.5, cy1 - 1.5):
            b.ext.box((px - 0.25, py - 0.25, 0), (px + 0.25, py + 0.25, cz), "trim", 1.0)
            b.lod.box((px - 0.25, py - 0.25, 0), (px + 0.25, py + 0.25, cz), "trim", 1.0)
            b.solid.add((px - 0.25, py - 0.25, 0), (px + 0.25, py + 0.25, cz))
    for ix in (cx0 + 5.5, cx1 - 5.5):
        b.ext.box((ix - 0.6, cy0 + 2.2, 0), (ix + 0.6, cy1 - 2.2, 0.22), "porch", 1.0)
        b.walk.add((ix - 0.6, cy0 + 2.2, -0.3), (ix + 0.6, cy1 - 2.2, 0.22))
        for py in (cy0 + 3.6, cy1 - 3.6):
            b.ext.box((ix - 0.35, py - 0.25, 0.22), (ix + 0.35, py + 0.25, 1.75), "metal", 1.0)
            b.ext.box((ix - 0.3, py - 0.27, 1.2), (ix + 0.3, py - 0.25, 1.6), "sign", 1.0)
            b.solid.add((ix - 0.35, py - 0.25, 0), (ix + 0.35, py + 0.25, 1.75))
    b.occ_extra = []
    b.extra_min_z = max(b.extra_min_z, -cy0)
    b.min_x = min(b.min_x, cx0)
    b.max_x = max(b.max_x, cx1)
    b.height = max(b.height, cz + 0.5)
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    return b


def town_hall(seed, mirror=False, walls=("brick", "factory_brick", "stucco")):
    """A town hall: council chamber on one side, offices on the other, an entrance lobby between them under a clock tower with a steep cap."""
    b = Building("town_hall", seed, cell_scale=1.6)
    t = T
    W, D = 24.0, 15.0
    Wt, Dt = W - t, D - t
    xa, xb = 9.5, 14.5
    yl = 7.5
    g = b.add_level([
        Room("lobby", "lobby", xa, t, xb, yl, "floor_checker"),
        Room("rear", "hall", xa, yl, xb, Dt, "floor_tiles"),
        Room("office_a", "office", t, t, xa, yl, "floor_wood"),
        Room("office_b", "office", t, yl, xa, Dt, "floor_wood"),
        Room("council", "council", xb, t, Wt, Dt, "floor_wood"),
    ], ceiling=4.2)
    u = b.add_level([Room("clock", "belfry", xa, t, xb, yl)], ceiling=4.2)
    door_x = (xa + xb) / 2
    b.ext_door(g, "lobby", "S", door_x, 2.0, main=True, head=3.0)
    b.connect(g, "lobby", "rear", door_x, 1.6, head=2.6)
    b.connect(g, "lobby", "office_a", 4.2, 1.0)
    b.connect(g, "lobby", "council", 4.2, 1.6, head=2.6)
    b.connect(g, "rear", "office_b", (yl + Dt) / 2 + 1.0, 1.0)
    b.facade(g, "S", width=1.3, sill=0.9, head=3.0, gap=1.4, margin=0.9)
    b.facade(g, "N", width=1.3, sill=0.9, head=3.0, gap=1.6, margin=1.0)
    for side in ("E", "W"):
        b.facade(g, side, width=1.3, sill=0.9, head=3.0, gap=1.8, margin=1.4)
    for side in ("S", "E", "W"):
        b.facade(u, side, width=1.9, sill=1.0, head=3.4, margin=0.6)
    b.facade(u, "N", mode="none")
    b.build_walls()
    b.build_floors()
    council = b.room(g, "council")
    for row in range(5):                                           # benches for the public, a dais for the council
        b.put(g, (council.x0 + 1.0, 2.4 + row * 1.5, 0), (council.x1 - 1.0, 2.9 + row * 1.5, 0.45), "furn_wood")
    b.put(g, (council.x0 + 0.8, Dt - 2.4, 0), (council.x1 - 0.8, Dt - 0.4, 0.4), "furn_wood")
    b.put(g, (council.x0 + 2.0, Dt - 1.6, 0.4), (council.x1 - 2.0, Dt - 0.9, 1.2), "furn_wood")
    for office in ("office_a", "office_b"):
        r = b.room(g, office)
        b.put(g, (r.x0 + 1.0, r.y0 + 1.2, 0), (r.x0 + 2.8, r.y0 + 2.1, 0.76), "furn_wood")
        b.put(g, (r.x0 + 0.1, r.y1 - 0.6, 0), (r.x0 + 3.0, r.y1 - 0.15, 1.9), "furn_wood")
    top0 = b.levels[0]["ceil"]
    porch(b, door_x, depth=3.0, width=6.4)
    b.roof_flat(0.0, xa - t, 0.0, D, top0, 0.9)
    b.roof_flat(xb + t, W, 0.0, D, top0, 0.9)
    b.roof_flat(xa - t, xb + t, yl + t, D, top0, 0.9)
    b.roof_hip(xa - t, xb + t, 0.0, yl + t, b.levels[1]["ceil"], pitch=1.1, overhang=0.35)
    gz = b.levels[1]["floor"]
    sign_board(b, door_x - 1.1, door_x + 1.1, gz + 0.8, gz + 3.0)          # the clock face
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    return b


def fire_station(seed, mirror=False, walls=("brick", "factory_brick", "concrete_wall")):
    """A fire station: a tall apparatus bay with two big doors (open), an office and a kitchen beside it, a store behind."""
    b = Building("fire_station", seed, cell_scale=1.6)
    t = T
    W, D = 17.0, 18.0
    Wt, Dt = W - t, D - t
    xb = 11.5
    yb = 14.0
    g = b.add_level([
        Room("bay", "bay", t, t, xb, yb, "floor_concrete"),
        Room("store", "store", t, yb, xb, Dt, "floor_concrete"),
        Room("office", "office", xb, t, Wt, 8.5, "floor_tiles"),
        Room("kitchen", "kitchen", xb, 8.5, Wt, Dt, "floor_tiles"),
    ], ceiling=5.0)
    b.ext_door(g, "office", "S", xb + 2.0, 1.1, main=True)
    for x in (3.3, 8.3):
        b.ext_door(g, "bay", "S", x, 3.9, head=4.2)
    b.connect(g, "bay", "office", 4.5, 1.1)
    b.connect(g, "bay", "store", 5.5, 2.0, head=3.0)
    b.connect(g, "office", "kitchen", xb + 3.0, 1.0)
    b.facade(g, "S", only=(xb, Wt), width=1.4, sill=0.9, head=2.2, gap=1.0, margin=0.6)
    b.facade(g, "N", mode="none")
    b.facade(g, "W", mode="none")
    b.facade(g, "E", width=1.4, sill=1.0, head=2.2, gap=1.6, margin=1.0)
    b.build_walls()
    b.build_floors()
    top = b.levels[0]["ceil"]
    b.put(g, (xb + 1.0, 2.0, 0), (xb + 2.0, 6.0, 0.76), "furn_wood")
    b.put(g, (xb + 0.2, 9.5, 0), (xb + 2.9, 10.4, 0.9), "counter")                 # ends before the kitchen door (at xb + 3.0): the kitchen behind it is open
    b.put(g, (t + 0.3, yb + 0.4, 0), (3.6, yb + 1.2, 2.2), "metal")                # the store's front shelves leave the doorway (at 5.5) clear
    b.put(g, (7.4, yb + 0.4, 0), (xb - 0.3, yb + 1.2, 2.2), "metal")
    b.put(g, (t + 0.3, Dt - 1.2, 0), (xb - 0.3, Dt - 0.3, 2.2), "metal")
    b.roof_flat(0.0, W, 0.0, D, top, 0.8)
    # a hose tower in the back corner: a plain square tower above the roof line
    for part in (b.ext, b.lod):
        part.box((Wt - 3.6, Dt - 3.6, top + 0.05), (Wt, Dt, top + 4.2), "ext_wall", 1.0)
        part.box((Wt - 3.7, Dt - 3.7, top + 4.2), (Wt + 0.1, Dt + 0.1, top + 4.5), "trim", 1.0)
    sign_board(b, 1.2, xb - 1.2, top + 0.15, top + 1.2)
    b.roof_kind = "metal_roof"
    b.walls_allowed = list(walls)
    return b


BLUEPRINTS = {
    "twostorey_a": dict(fn=twostorey_a, type="twostorey", kwargs=dict(seed=11, ridge="x")),
    "twostorey_b": dict(fn=twostorey_a, type="twostorey", kwargs=dict(seed=12, ridge="y", wx=1.25), mirror=True),
    "twostorey_c": dict(fn=twostorey_a, type="twostorey", kwargs=dict(seed=13, roof="hip", cladding=("brick", "stucco")), mirror=False),
    "twostorey_d": dict(fn=twostorey_a, type="twostorey", kwargs=dict(seed=14, ridge="x", wx=1.45, cladding=("brick", "stucco", "siding")), mirror=True),
    "twostorey_e": dict(fn=twostorey_a, type="twostorey", kwargs=dict(seed=15, roof="hip", wx=1.3), mirror=True),
    "apartment_a": dict(fn=apartment, type="apartment", kwargs=dict(seed=21, storeys=3, length=22.0)),
    "apartment_b": dict(fn=apartment, type="apartment", kwargs=dict(seed=22, storeys=4, length=24.0, depth=13.0), mirror=True),
    "shop_a": dict(fn=shop, type="shop", kwargs=dict(seed=31, width=7.4)),
    "shop_b": dict(fn=shop, type="shop", kwargs=dict(seed=32, width=9.0, door_at=-1.8)),
    "shop_c": dict(fn=shop, type="shop", kwargs=dict(seed=33, width=8.0, door_at=1.5), mirror=True),
    "bungalow_a": dict(fn=bungalow_a, type="bungalow", kwargs=dict(seed=41)),
    "bungalow_b": dict(fn=bungalow_b, type="bungalow", kwargs=dict(seed=42)),
    "bungalow_c": dict(fn=bungalow_a, type="bungalow", kwargs=dict(seed=43), mirror=True),
    "diner_a": dict(fn=diner, type="diner", kwargs=dict(seed=51)),
    "strip_a": dict(fn=strip_mall, type="strip", kwargs=dict(seed=61, units=4)),
    "strip_b": dict(fn=strip_mall, type="strip", kwargs=dict(seed=62, units=3, unit_w=9.5), mirror=True),
    "supermarket_a": dict(fn=supermarket, type="supermarket", kwargs=dict(seed=71)),
    "town_hall_a": dict(fn=town_hall, type="town_hall", kwargs=dict(seed=141)),
    "fire_station_a": dict(fn=fire_station, type="fire_station", kwargs=dict(seed=151)),
    "church_a": dict(fn=church, type="church", kwargs=dict(seed=91)),
    "school_a": dict(fn=school, type="school", kwargs=dict(seed=101)),
    "school_b": dict(fn=school, type="school", kwargs=dict(seed=102, classrooms=3, class_w=8.2, gym_w=13.0), mirror=True),
    "barn_a": dict(fn=barn, type="barn", kwargs=dict(seed=111)),
    "barn_b": dict(fn=barn, type="barn", kwargs=dict(seed=112, width=12.0, depth=18.0), mirror=True),
    "cabin_a": dict(fn=cabin, type="cabin", kwargs=dict(seed=121)),
    "cabin_b": dict(fn=cabin, type="cabin", kwargs=dict(seed=122), mirror=True),
    "petrol_a": dict(fn=petrol_station, type="petrol", kwargs=dict(seed=131)),
    "warehouse_a": dict(fn=warehouse, type="warehouse", kwargs=dict(seed=81)),
    "warehouse_b": dict(fn=warehouse, type="warehouse", kwargs=dict(seed=82, width=24.0, depth=36.0, bays=(5.0, 11.0), closed=(0.0, 1.0), office_side="E", ceiling=5.2)),
    "warehouse_c": dict(fn=warehouse, type="warehouse", kwargs=dict(seed=83, width=20.0, depth=30.0, bays=(11.0,), closed=(0.5,), office_w=7.0, pitch=0.2, ceiling=4.8)),
}


# ---- Blender export ----------------------------------------------------------------------------------------------------------------------

def build_one(key, spec, preview):
    H.reset_scene()
    b = spec["fn"](**spec["kwargs"])
    mirror = spec.get("mirror", False)
    parts, solid_part, walk_part, occ = b.finish(mirror)
    ext, inn, glass, lod = [H.to_object(p) for p in parts]
    solid = H.to_object(solid_part)
    walk = H.to_object(walk_part)
    bpy.ops.mesh.primitive_plane_add(size=160, location=(0, 0, 0))
    ground = bpy.context.active_object
    ground.name = "bake_ground"
    glass.hide_render = True
    solid.hide_render = True
    walk.hide_render = True
    # the LOD copy sits exactly on the real exterior, so each is baked on its own with the other hidden (together they would shade each other black)
    lod.hide_render = True
    H.bake_shading([ext, inn], ground)
    lod.hide_render = False
    for o in (ext, inn):
        o.hide_render = True
    H.bake_shading([lod], ground)
    for o in (ext, inn):
        o.hide_render = False
    glass.data.color_attributes.new("Col", "BYTE_COLOR", "POINT")
    for c in glass.data.color_attributes["Col"].data:
        c.color = (1, 1, 1, 1)
    for o in (solid, walk):
        o.data.materials.clear()
    if preview:
        ground.hide_render = False
        lod.hide_render = True                  # it sits exactly on the exterior; the picture is of the real building
        info_for_cam = {"min_x": b.min_x, "max_x": b.max_x}
        H.render_preview(f"/tmp/building_{key}.png", info_for_cam)
    bpy.data.objects.remove(ground)
    bpy.ops.object.select_all(action="DESELECT")
    for o in (ext, inn, glass, lod, solid, walk):
        o.select_set(True)
    os.makedirs(OUT, exist_ok=True)
    bpy.ops.export_scene.gltf(filepath=os.path.join(OUT, key + ".glb"), use_selection=True, export_format="GLB",
                              export_vertex_color="ACTIVE", export_all_vertex_colors=False, export_normals=True,
                              export_texcoords=True, export_materials="EXPORT", export_image_format="NONE", export_yup=True)
    # footprint in the game's frame: x along the street, z towards it (z = -y)
    min_x, max_x = (-b.max_x, -b.min_x) if mirror else (b.min_x, b.max_x)
    door_x = -b.main_door_x if mirror else b.main_door_x
    info = {
        "key": key, "type": spec["type"], "file": f"res://assets/buildings/{key}.glb",
        "width": round(b.max_x - b.min_x - 2 * OVERHANG, 2), "depth": round(b.max_y, 2),
        "min_x": round(min_x, 3), "max_x": round(max_x, 3),
        "min_z": round(-(b.max_y + OVERHANG), 3), "max_z": round(b.extra_min_z, 3),
        "door_x": round(door_x, 3), "garage": None, "porch": b.porch, "height": round(b.height, 3), "storeys": len(b.levels),
        "walls": b.walls_allowed, "roof": b.roof_kind, "interior": True, "tint": getattr(b, "tint", ""),
        "lot_min": round(max_x - min_x + 5.0, 2),
        "occluder": [round(v, 3) for tri in ((([(-x, y, z) for (x, y, z) in reversed(t)]) if False else t) for t in occ) for (x, y, z) in tri for v in (x, z, -y)],
        "triangles": sum(len(p.faces) * 2 for p in parts[:3]), "lod_triangles": len(parts[3].faces) * 2,
    }
    return info


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--only", default=None)
    parser.add_argument("--preview", action="store_true")
    args = parser.parse_args()
    only = set(args.only.split(",")) if args.only else None
    index_path = os.path.join(OUT, "buildings.json")
    index = json.load(open(index_path)) if os.path.exists(index_path) else {"variants": []}
    by_key = {v["key"]: v for v in index["variants"]}
    for key, spec in BLUEPRINTS.items():
        if only and key not in only:
            continue
        info = build_one(key, spec, args.preview)
        by_key[key] = info
        print(f"{key}: {info['width']} x {info['depth']} m, {info['storeys']} storeys, ~{info['triangles']} triangles, LOD {info['lod_triangles']}", flush=True)
    index["variants"] = [by_key[k] for k in sorted(by_key)]
    os.makedirs(OUT, exist_ok=True)
    json.dump(index, open(index_path, "w"), indent=1)


if __name__ == "__main__":
    main()
