"""A small architecture engine for rectilinear buildings, on top of the kit in make_houses.py (same scale, same surfaces, same baking).

You describe a building as storeys of rectangular rooms (inner coordinates, x along the street, y away from it, z up). The engine:
  * finds where rooms touch (partitions, with doorways where you say so) and where they face the outside (exterior walls, with windows
    placed automatically along them, and doors where you say so);
  * lays floors and ceilings, stairs between storeys (with the stairwell left open), and a roof over each block;
  * adds furniture blocks, collision (solid boxes, walkable floors and stair ramps), occluders for the game's occlusion culling,
    and a low-poly LOD copy of the whole building for when it is far away.

Everything comes out in the same objects as the houses (exterior, interior, glass, lod, collision_solid, collision_walk), so the game
treats every building the same way. See make_buildings.py for the blueprints.
"""
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import make_houses as H  # noqa: E402  (bpy comes in through it)
from make_houses import (Part, Boxes, wall, window_dressing, gable_roof, shed_roof, merge, openings_panels,  # noqa: E402
                         FLOOR, T, PT, CEIL, DOOR_H, OVERHANG, ROOF_T, PITCH, X, Y, Z)
from mathutils import Vector  # noqa: E402

SLAB = 0.20
DOOR_CLEAR = 0.85         # furniture keeps this far back from both sides of a doorway
EPS = 0.03


class Room:
    """A rectangle of floor on one storey: inner coordinates. kind is free text the furnishing code looks at."""

    def __init__(self, name, kind, x0, y0, x1, y1, floor="floor_wood", ceiling=True, void=False):
        self.name, self.kind = name, kind
        self.x0, self.y0, self.x1, self.y1 = min(x0, x1), min(y0, y1), max(x0, x1), max(y0, y1)
        self.floor, self.ceiling, self.void = floor, ceiling, void     # void: no floor (the stairwell above a stair run)

    def edge(self, side):
        """(axis, coordinate, from, to) of one side: S is the y0 edge, N the y1 edge, W the x0 edge, E the x1 edge."""
        if side == "S":
            return "x", self.y0, self.x0, self.x1
        if side == "N":
            return "x", self.y1, self.x0, self.x1
        if side == "W":
            return "y", self.x0, self.y0, self.y1
        return "y", self.x1, self.y0, self.y1


OPPOSITE = {"S": "N", "N": "S", "W": "E", "E": "W"}


class Building:
    def __init__(self, key, seed=1, cell_scale=1.0):
        """cell_scale > 1 makes the baked-shading grid of the exterior and interior coarser, for big plain buildings (warehouses ...)."""
        self.key = key
        self.rng = random.Random(seed)
        self.ext, self.inn, self.glass = Part("exterior", cell_scale), Part("interior", cell_scale), Part("glass")
        self.lod = Part("lod", cell_scale=7.0)
        self.solid, self.walk = Boxes(), Boxes()
        self.ramps = Part("ramps")
        self.levels = []
        self.doors = []            # (level, room a, room b, coordinate along the shared edge, width)
        self.ext_doors = []        # (level, room, side, coordinate along the edge, width, is_main)
        self.facade_rules = {}     # (level, side) -> dict overriding the default windows
        self.occ = []              # occluder triangles, Blender coordinates
        self.roof_tops = []
        self.main_door_x = 0.0
        self.extra_min_z = 0.0     # how far things (porch, awning) stand out in front of the front wall
        self.garage = None
        self.porch = False
        self.height = 0.0
        self.max_y = 0.0
        self.min_x = 1e9
        self.max_x = -1e9
        self.roof_kind = "shingles"
        self.walls_allowed = ["siding", "brick", "stucco"]

    # ---- description ---------------------------------------------------------------------------------------------------------------

    def add_level(self, rooms, ceiling=CEIL):
        k = len(self.levels)
        z_floor = FLOOR if k == 0 else self.levels[-1]["ceil"] + SLAB
        self.levels.append({"k": k, "floor": z_floor, "ceil": z_floor + ceiling, "rooms": rooms})
        return k

    def room(self, level, name):
        for r in self.levels[level]["rooms"]:
            if r.name == name:
                return r
        raise KeyError(name)

    def connect(self, level, a, b, at, width=0.95, head=DOOR_H):
        """A doorway between two rooms that share a wall, centred at coordinate `at` along it."""
        self.doors.append((level, a, b, at, width, head))

    def ext_door(self, level, room, side, at, width=1.0, main=False, head=DOOR_H):
        self.ext_doors.append((level, room, side, at, width, main, head))
        if main:
            self.main_door_x = at

    def facade(self, level, side, **kw):
        """Override the windows on one outside wall: mode ('grid', 'none', 'storefront'), width, sill, head, gap, margin,
        only=(from, to) to confine them to a stretch of the wall, piers=[coordinates] to keep them off party walls."""
        self.facade_rules[(level, side)] = kw

    # ---- walls -------------------------------------------------------------------------------------------------------------------

    def _shared(self, level):
        """All partition runs on a storey: [(axis, c, lo, hi, room a, room b)], and what is left of each room's edges (outside)."""
        rooms = self.levels[level]["rooms"]
        parts = []
        ext = {}          # (side, rounded coordinate) -> list of intervals
        for i, r in enumerate(rooms):
            for side in "SNWE":
                axis, c, a0, a1 = r.edge(side)
                covered = []
                for j, q in enumerate(rooms):
                    if j == i:
                        continue
                    qaxis, qc, qa0, qa1 = q.edge(OPPOSITE[side])
                    if abs(qc - c) > EPS:
                        continue
                    lo, hi = max(a0, qa0), min(a1, qa1)
                    if hi - lo > 0.05:
                        covered.append((lo, hi))
                        if i < j:
                            parts.append((axis, c, lo, hi, r, q))
                covered.sort()
                cursor = a0
                for lo, hi in covered + [(a1, a1)]:
                    if lo - cursor > 0.05:
                        ext.setdefault((side, round(c, 3)), []).append((cursor, lo))
                    cursor = max(cursor, hi)
        merged = []
        for (side, c), runs in ext.items():
            runs.sort()
            cur = list(runs[0])
            for lo, hi in runs[1:]:
                if lo - cur[1] < 0.06:
                    cur[1] = max(cur[1], hi)
                else:
                    merged.append((side, c, cur[0], cur[1]))
                    cur = [lo, hi]
            merged.append((side, c, cur[0], cur[1]))
        return parts, merged

    def _door_openings(self, level, ra, rb):
        out = []
        zf = self.levels[level]["floor"]
        for lv, a, b, at, w, head in self.doors:
            if lv == level and {a, b} == {ra.name, rb.name}:
                out.append((at - w / 2, at + w / 2, zf, zf + head))
        return out

    def _windows(self, level, side, c, a0, a1, doors):
        """Window openings along an outside wall segment [a0, a1], keeping clear of doors."""
        zf = self.levels[level]["floor"]
        rule = {"mode": "grid", "width": 1.3, "sill": 0.85, "head": 2.05, "gap": 1.1, "margin": 0.9}
        rule.update(self.facade_rules.get((level, side), {}))
        if rule["mode"] == "none":
            return []
        if "only" in rule:                       # windows only within this stretch of the wall
            a0, a1 = max(a0, rule["only"][0]), min(a1, rule["only"][1])
            if a1 - a0 < 0.5:
                return []
        keep_out = [(d[0] - 0.25, d[1] + 0.25) for d in doors]
        keep_out += [(p - 0.3, p + 0.3) for p in rule.get("piers", [])]       # party walls and the like: no window across them
        out = []
        if rule["mode"] == "storefront":
            # one big window each side of the door(s), between the piers
            lo = a0 + rule.get("margin", 0.5)
            hi = a1 - rule.get("margin", 0.5)
            cursor = lo
            for d0, d1 in sorted(keep_out) + [(hi, hi)]:
                if d0 - cursor > 0.8:
                    out.append((cursor, d0, zf + rule.get("sill", 0.45), zf + rule.get("head", 2.65)))
                cursor = max(cursor, d1)
            return out
        ww, gap, margin = rule["width"], rule["gap"], rule["margin"]
        usable = (a1 - a0) - 2 * margin
        if usable < ww:
            return []
        n = int((usable + gap) // (ww + gap))
        if n < 1:
            return []
        for i in range(n):
            centre = a0 + margin + ww / 2 + (0 if n == 1 else i * (usable - ww) / (n - 1))
            if n == 1:
                centre = (a0 + a1) / 2
            o = (centre - ww / 2, centre + ww / 2, zf + rule["sill"], zf + rule["head"])
            if any(o[0] < k1 and o[1] > k0 for k0, k1 in keep_out):
                continue
            out.append(o)
        return out

    def build_walls(self):
        for k, lv in enumerate(self.levels):
            zf, zc = lv["floor"], lv["ceil"]
            z_out0 = 0.0 if k == 0 else self.levels[k - 1]["ceil"]
            parts, ext = self._shared(k)
            for axis, c, lo, hi, ra, rb in parts:
                openings = self._door_openings(k, ra, rb)
                wall(self.inn, self.inn, axis, c - PT / 2, 1, lo, hi, openings, "int_wall", "int_wall", self.inn, "int_wall",
                     out_z=(zf, zc), in_z=(zf, zc), thickness=PT, solid=self.solid, floor_z=zf, solid_z=(zf - 0.1, zc))
            for side, c, a0, a1 in ext:
                axis = "x" if side in "SN" else "y"
                inward = 1 if side in "SW" else -1
                c_out = c - T if inward > 0 else c + T
                doors = []
                for lv2, room, dside, at, w, main, head in self.ext_doors:
                    if lv2 == k and dside == side and a0 - 0.01 <= at <= a1 + 0.01:
                        doors.append((at - w / 2, at + w / 2, zf, zf + head))
                windows = self._windows(k, side, c, a0, a1, doors)
                openings = doors + windows
                if axis == "x":
                    wa0, wa1, out_range = a0 - T, a1 + T, None
                else:
                    wa0, wa1, out_range = a0, a1, (a0 - T, a1 + T)
                wall(self.ext, self.inn, axis, c_out, inward, wa0, wa1, openings, "ext_wall", "int_wall", self.ext, "trim",
                     out_z=(z_out0, zc), in_z=(zf, zc), solid=self.solid, out_range=out_range, floor_z=zf, solid_z=(z_out0, zc))
                for o in windows:
                    window_dressing(self.ext, self.glass, axis, c_out, inward, o[0], o[1], o[2], o[3])
                self._record_outline(k, side, axis, c_out, inward, wa0, wa1, out_range, openings, doors, z_out0, zc)

    def _record_outline(self, k, side, axis, c_out, inward, wa0, wa1, out_range, openings, doors, z0, z1):
        """Occluder triangles and the LOD copy of one outside wall."""
        oa, ob = out_range or (wa0, wa1)
        for r in openings_panels(oa, ob, z0, z1, openings):
            if axis == "x":
                pts = [(r[0], c_out, r[2]), (r[1], c_out, r[2]), (r[1], c_out, r[3]), (r[0], c_out, r[3])]
            else:
                pts = [(c_out, r[0], r[2]), (c_out, r[1], r[2]), (c_out, r[1], r[3]), (c_out, r[0], r[3])]
            self.occ.append([pts[0], pts[1], pts[2]])
            self.occ.append([pts[0], pts[2], pts[3]])
        facing = {("x", 1): "-y", ("x", -1): "+y", ("y", 1): "-x", ("y", -1): "+x"}[(axis, inward)]
        self.lod.wall_rect(facing, c_out, oa, ob, z0, z1, "ext_wall")
        off = -0.03 * inward
        door_spans = {(d[0], d[1]) for d in doors}
        for o in openings:
            is_door = (o[0], o[1]) in door_spans
            self.lod.wall_rect(facing, c_out + off, o[0], o[1], o[2], o[3], "door" if is_door else "glass_lod")
        for o in openings:
            self.min_x = min(self.min_x, o[0]) if axis == "x" else self.min_x
        if axis == "x":
            self.min_x = min(self.min_x, oa)
            self.max_x = max(self.max_x, ob)
            self.max_y = max(self.max_y, c_out if inward < 0 else c_out)
        else:
            self.min_x = min(self.min_x, c_out)
            self.max_x = max(self.max_x, c_out)
            self.max_y = max(self.max_y, ob)

    # ---- floors, ceilings, stairs ----------------------------------------------------------------------------------------------------

    def build_floors(self):
        for k, lv in enumerate(self.levels):
            zf, zc = lv["floor"], lv["ceil"]
            for r in lv["rooms"]:
                if not r.void:
                    self.inn.flat_rect("+z", zf, r.x0, r.x1, r.y0, r.y1, r.floor)
                    self.walk.add((r.x0, r.y0, zf - (0.5 if k == 0 else SLAB + 0.3)), (r.x1, r.y1, zf))
                if r.ceiling:
                    self.inn.flat_rect("-z", zc, r.x0, r.x1, r.y0, r.y1, "ceiling")
            # thresholds through the outside doors
            for lv2, room, side, at, w, main, head in self.ext_doors:
                if lv2 != k:
                    continue
                r = self.room(k, room)
                axis, c, a0, a1 = r.edge(side)
                inward = 1 if side in "SW" else -1
                lo_c, hi_c = (c - T, c) if inward > 0 else (c, c + T)
                if axis == "x":
                    self.inn.flat_rect("+z", zf, at - w / 2, at + w / 2, lo_c, hi_c, r.floor)
                    self.walk.add((at - w / 2, lo_c, zf - 0.5), (at + w / 2, hi_c, zf))
                else:
                    self.inn.flat_rect("+z", zf, lo_c, hi_c, at - w / 2, at + w / 2, r.floor)
                    self.walk.add((lo_c, at - w / 2, zf - 0.5), (hi_c, at + w / 2, zf))

    def stairs(self, level, room_name, direction="+y", width=None, tread_mat="furn_wood"):
        """A straight flight in a stair room on `level`, rising to the next storey in direction +y or -y (or +x / -x)."""
        r = self.room(level, room_name)
        z0 = self.levels[level]["floor"]
        z1 = self.levels[level + 1]["floor"]
        rise = z1 - z0
        n = max(8, int(round(rise / 0.18)))
        step_h = rise / n
        if direction in ("+y", "-y"):
            x0, x1 = r.x0 + 0.05, r.x1 - 0.05
            y_start, y_end = (r.y0, r.y1) if direction == "+y" else (r.y1, r.y0)
            tread = (y_end - y_start) / n
            for i in range(n):
                ya, yb = sorted((y_start + i * tread, y_start + (i + 1) * tread))
                self.inn.box((x0, ya, z0), (x1, yb, z0 + (i + 1) * step_h), tread_mat, 0.5)
            self._ramp(x0, x1, y_start, y_end, z0, z1, axis="y")
        else:
            y0, y1 = r.y0 + 0.05, r.y1 - 0.05
            x_start, x_end = (r.x0, r.x1) if direction == "+x" else (r.x1, r.x0)
            tread = (x_end - x_start) / n
            for i in range(n):
                xa, xb = sorted((x_start + i * tread, x_start + (i + 1) * tread))
                self.inn.box((xa, y0, z0), (xb, y1, z0 + (i + 1) * step_h), tread_mat, 0.5)
            self._ramp(y0, y1, x_start, x_end, z0, z1, axis="x")

    def _ramp(self, a0, a1, s0, s1, z0, z1, axis, thick=0.3):
        """A walkable slope (a closed prism) from s0 (height z0) to s1 (height z1), spanning a0..a1 across."""
        p = self.ramps
        if axis == "y":
            P = lambda a, s, z: (a, s, z)
        else:
            P = lambda a, s, z: (s, a, z)
        top = [P(a0, s0, z0), P(a1, s0, z0), P(a1, s1, z1), P(a0, s1, z1)]
        bot = [P(a0, s0, z0 - thick), P(a1, s0, z0 - thick), P(a1, s1, z1 - thick), P(a0, s1, z1 - thick)]
        def quad(pts):
            base = len(p.verts)
            p.verts.extend(Vector(v) for v in pts)
            p.faces.append(([base, base + 1, base + 2, base + 3], "trim", [(0, 0), (1, 0), (1, 1), (0, 1)]))
        quad(top)
        quad(list(reversed(bot)))
        quad([top[0], top[1], bot[1], bot[0]])
        quad([top[2], top[3], bot[3], bot[2]])
        quad([top[1], top[2], bot[2], bot[1]])
        quad([top[3], top[0], bot[0], bot[3]])

    # ---- furniture ------------------------------------------------------------------------------------------------------------------

    def _door_zones(self, level):
        """Rectangles (x0, y0, x1, y1) in front of every doorway of a storey, on both sides of it and as wide as the opening: the way through."""
        key = (level, len(self.doors), len(self.ext_doors))
        cache = self.__dict__.setdefault("_zone_cache", {})
        if key in cache:
            return cache[key]
        zones = []
        parts, _ext = self._shared(level)
        for axis, c, _lo, _hi, ra, rb in parts:
            for a0, a1, _z0, _z1 in self._door_openings(level, ra, rb):
                if axis == "x":
                    zones.append((a0, c - DOOR_CLEAR, a1, c + DOOR_CLEAR))
                else:
                    zones.append((c - DOOR_CLEAR, a0, c + DOOR_CLEAR, a1))
        for lv, room, side, at, w, _main, _head in self.ext_doors:
            if lv != level:
                continue
            axis, c, _a0, _a1 = self.room(level, room).edge(side)
            d = DOOR_CLEAR if side in "SW" else -DOOR_CLEAR           # into the room: +y or +x from the S and W edges, -y or -x from the others
            lo_c, hi_c = min(c, c + d), max(c, c + d)
            zones.append((at - w / 2, lo_c, at + w / 2, hi_c) if axis == "x" else (lo_c, at - w / 2, hi_c, at + w / 2))
        cache[key] = zones
        return zones

    def _in_a_doorway(self, level, lo, hi):
        x0, x1 = min(lo[0], hi[0]), max(lo[0], hi[0])
        y0, y1 = min(lo[1], hi[1]), max(lo[1], hi[1])
        return any(x0 < zx1 and x1 > zx0 and y0 < zy1 and y1 > zy0 for zx0, zy0, zx1, zy1 in self._door_zones(level))

    def put(self, level, lo, hi, mat, block=True, clear=False):
        """A furniture block: lo/hi are (x, y, height above that storey's floor). With clear=True it is left out if it would stand in the way
        of a doorway (see _door_zones), so that every door can be walked through."""
        if clear and self._in_a_doorway(level, lo, hi):
            return
        zf = self.levels[level]["floor"]
        self.inn.box((lo[0], lo[1], zf + lo[2]), (hi[0], hi[1], zf + hi[2]), mat, 0.5)
        if block:
            self.solid.add((lo[0], lo[1], zf), (hi[0], hi[1], zf + hi[2]))

    # ---- roofs (built into the real exterior and into the LOD copy) --------------------------------------------------------------------------

    def roof_gable(self, x0, x1, y0, y1, top, ridge, pitch=None, oh_len=(OVERHANG, OVERHANG), oh_span=(OVERHANG, OVERHANG)):
        ridge_z = None
        for part in (self.ext, self.lod):
            ridge_z = gable_roof(part, x0, x1, y0, y1, top, ridge, oh_len=oh_len, oh_span=oh_span, pitch=pitch)
        p = PITCH if pitch is None else pitch
        if ridge == "x":
            for x in (x0, x1):
                self.occ.append([(x, y0, top), (x, y1, top), (x, (y0 + y1) / 2, ridge_z)])
        else:
            for y in (y0, y1):
                self.occ.append([(x0, y, top), (x1, y, top), ((x0 + x1) / 2, y, ridge_z)])
        self.height = max(self.height, ridge_z + ROOF_T)
        self.min_x = min(self.min_x, x0 - oh_span[0] if ridge == "x" else x0 - oh_len[0])
        self.max_x = max(self.max_x, x1 + oh_span[1] if ridge == "x" else x1 + oh_len[1])
        return ridge_z

    def roof_hip(self, x0, x1, y0, y1, top, pitch=0.5, overhang=0.5):
        for part in (self.ext, self.lod):
            hip_roof(part, x0, x1, y0, y1, top, pitch, overhang)
        half = min(x1 - x0, y1 - y0) / 2
        self.height = max(self.height, top + half * pitch + ROOF_T)
        self.min_x = min(self.min_x, x0 - overhang)
        self.max_x = max(self.max_x, x1 + overhang)

    def roof_flat(self, x0, x1, y0, y1, top, parapet=0.7, mat_wall="ext_wall"):
        for part in (self.ext, self.lod):
            flat_roof(part, x0, x1, y0, y1, top, parapet, mat_wall)
        self.height = max(self.height, top + parapet + 0.15)
        self.min_x = min(self.min_x, x0 - T)
        self.max_x = max(self.max_x, x1 + T)

    def awning(self, x0, x1, y_wall, depth, z_top, z_front, mat="awning"):
        """A sloping awning off a front wall (y_wall is the outer face, depth reaches towards -y)."""
        for part in (self.ext, self.lod):
            up = Vector((0, 0, 0.03))
            start = Vector((x0, y_wall - depth, z_front))
            du = Vector((x1 - x0, 0, 0))
            dv = Vector((0, depth, z_top - z_front))
            part.quad(start + up, du, dv, mat, 0.5, X, dv.normalized())
            part.quad(start + du, -du, dv, "trim", 0.5, X, dv.normalized())
            part.quad(start, du, up, mat, 0.5, X, Z)
            for corner in (start, start + du):
                part.quad(corner, dv, up, mat, 0.5)
                part.quad(corner + up, dv, -up, mat, 0.5)
        self.extra_min_z = max(self.extra_min_z, depth)

    # ---- the end ----------------------------------------------------------------------------------------------------------------------------

    def finish(self, mirror=False):
        parts = [self.ext, self.inn, self.glass, self.lod]
        solid_part = self.solid.to_part("collision_solid")
        walk_part = self.walk.to_part("collision_walk")
        merge(walk_part, self.ramps)
        occ = self.occ
        if mirror:
            for p in parts + [solid_part, walk_part]:
                p.mirror_x()
            occ = [[(-x, y, z) for (x, y, z) in reversed(tri)] for tri in occ]
        return parts, solid_part, walk_part, occ


# ---- roof shapes not in the house kit ------------------------------------------------------------------------------------------------------

def hip_roof(part, x0, x1, y0, y1, top, pitch=0.5, overhang=0.5):
    """A hip roof over the outer rectangle: four sloping faces meeting at a ridge (or a point if it is square)."""
    ox0, ox1, oy0, oy1 = x0 - overhang, x1 + overhang, y0 - overhang, y1 + overhang
    w, d = x1 - x0, y1 - y0
    half = min(w, d) / 2
    ridge_z = top + half * pitch
    eave_z = top - overhang * pitch
    # ridge ends
    if w >= d:
        r0, r1 = Vector((x0 + half, y0 + d / 2, ridge_z)), Vector((x1 - half, y0 + d / 2, ridge_z))
    else:
        r0, r1 = Vector((x0 + w / 2, y0 + half, ridge_z)), Vector((x0 + w / 2, y1 - half, ridge_z))
    a, b, c, e = Vector((ox0, oy0, eave_z)), Vector((ox1, oy0, eave_z)), Vector((ox1, oy1, eave_z)), Vector((ox0, oy1, eave_z))
    up = Vector((0, 0, ROOF_T))
    faces = []
    if w >= d:
        faces = [(a, b, r1, r0), (b, c, r1), (c, e, r0, r1), (e, a, r0)]
    else:
        faces = [(a, b, r0), (b, c, r1, r0), (c, e, r1), (e, a, r0, r1)]
    for f in faces:
        n = (f[1] - f[0]).cross(f[-1] - f[0]).normalized()
        if n.z < 0:
            n = -n
            f = tuple(reversed(f))
        pts_top = [p + up for p in f]
        _poly(part, pts_top, "roof")
        _poly(part, list(reversed(f)), "trim")
    # fascia round the eaves
    for p0, p1 in ((a, b), (b, c), (c, e), (e, a)):
        part.quad(p0, p1 - p0, up, "trim", 2.0)
        part.quad(p1 + up, p0 - p1, -up, "trim", 2.0)


def _poly(part, pts, mat):
    """A convex polygon (3 or 4 corners) facing up (UV in metres across the world axes)."""
    pts = list(pts)
    if len(pts) == 3:
        part.tri(pts[0], pts[1], pts[2], mat, X, Y)
    else:
        part.tri(pts[0], pts[1], pts[2], mat, X, Y)
        part.tri(pts[0], pts[2], pts[3], mat, X, Y)


def flat_roof(part, x0, x1, y0, y1, top, parapet=0.7, mat_wall="ext_wall"):
    """A flat roof with a parapet round it."""
    part.flat_rect("+z", top + 0.05, x0 - T, x1 + T, y0 - T, y1 + T, "roof", 1.0)
    z0, z1 = top, top + parapet
    part.wall_rect("-y", y0 - T, x0 - T, x1 + T, z0, z1, mat_wall)
    part.wall_rect("+y", y1 + T, x0 - T, x1 + T, z0, z1, mat_wall)
    part.wall_rect("-x", x0 - T, y0 - T, y1 + T, z0, z1, mat_wall)
    part.wall_rect("+x", x1 + T, y0 - T, y1 + T, z0, z1, mat_wall)
    # inner faces of the parapet, and a cap
    part.wall_rect("+y", y0, x0, x1, top, z1, mat_wall)
    part.wall_rect("-y", y1, x0, x1, top, z1, mat_wall)
    part.wall_rect("+x", x0, y0, y1, top, z1, mat_wall)
    part.wall_rect("-x", x1, y0, y1, top, z1, mat_wall)
    part.flat_rect("+z", z1, x0 - T, x1 + T, y0 - T, y0, "trim", 1.0)
    part.flat_rect("+z", z1, x0 - T, x1 + T, y1, y1 + T, "trim", 1.0)
    part.flat_rect("+z", z1, x0 - T, x0, y0, y1, "trim", 1.0)
    part.flat_rect("+z", z1, x1, x1 + T, y0, y1, "trim", 1.0)
