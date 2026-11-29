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


def bed(b, level, x, y, along="y", width=1.5, length=2.0, head_at="+"):
    """A bed with a headboard at one end."""
    if along == "y":
        b.put(level, (x - width / 2, y, 0), (x + width / 2, y + length, 0.5), "fabric")
        hy = y + length - 0.08 if head_at == "+" else y
        b.put(level, (x - width / 2, hy, 0.5), (x + width / 2, hy + 0.08, 1.05), "furn_wood", False)
    else:
        b.put(level, (x, y - width / 2, 0), (x + length, y + width / 2, 0.5), "fabric")
        hx = x + length - 0.08 if head_at == "+" else x
        b.put(level, (hx, y - width / 2, 0.5), (hx + 0.08, y + width / 2, 1.05), "furn_wood", False)


def living_room(b, level, r):
    b.put(level, (r.x0 + 0.1, (r.y0 + r.y1) / 2 - 1.0, 0), (r.x0 + 1.0, (r.y0 + r.y1) / 2 + 1.0, 0.45), "fabric")
    b.put(level, (r.x0 + 0.1, (r.y0 + r.y1) / 2 - 1.0, 0.45), (r.x0 + 0.35, (r.y0 + r.y1) / 2 + 1.0, 0.85), "fabric", False)
    b.put(level, (r.x0 + 1.5, (r.y0 + r.y1) / 2 - 0.55, 0), (r.x0 + 2.1, (r.y0 + r.y1) / 2 + 0.55, 0.42), "furn_wood")
    b.put(level, (r.x1 - 0.5, (r.y0 + r.y1) / 2 - 0.8, 0), (r.x1 - 0.05, (r.y0 + r.y1) / 2 + 0.8, 0.55), "furn_wood")
    b.put(level, (r.x1 - 0.12, (r.y0 + r.y1) / 2 - 0.55, 0.55), (r.x1 - 0.06, (r.y0 + r.y1) / 2 + 0.55, 1.2), "appliance", False)


def kitchen(b, level, r):
    b.put(level, (r.x0, r.y1 - 0.62, 0), (min(r.x0 + 3.2, r.x1), r.y1, 0.88), "counter")
    b.put(level, (r.x0, r.y1 - 0.64, 0.88), (min(r.x0 + 3.2, r.x1), r.y1, 0.92), "furn_wood", False)
    b.put(level, (r.x0 + 1.0, r.y1 - 0.6, 0.92), (r.x0 + 1.6, r.y1 - 0.05, 0.96), "appliance", False)
    b.put(level, (min(r.x0 + 3.3, r.x1 - 0.8), r.y1 - 0.72, 0), (min(r.x0 + 4.1, r.x1), r.y1, 1.8), "appliance")
    tx, ty = (r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2 - 0.4
    b.put(level, (tx - 0.8, ty - 0.45, 0.72), (tx + 0.8, ty + 0.45, 0.76), "furn_wood")
    for cx, cy in ((tx - 0.45, ty - 0.75), (tx + 0.45, ty - 0.75), (tx - 0.45, ty + 0.75), (tx + 0.45, ty + 0.75)):
        b.put(level, (cx - 0.2, cy - 0.2, 0.42), (cx + 0.2, cy + 0.2, 0.46), "furn_wood")
        b.put(level, (cx - 0.2, cy - 0.2 if cy < ty else cy + 0.16, 0.46), (cx + 0.2, cy - 0.16 if cy < ty else cy + 0.2, 0.9), "furn_wood", False)


def bedroom(b, level, r, size=1.5):
    bed(b, level, r.x1 - 1.2 if (r.x1 - r.x0) > 3.6 else (r.x0 + r.x1) / 2, r.y1 - 2.2, "y", size, 2.0, "+")
    b.put(level, (r.x0 + 0.1, r.y0 + 0.1, 0), (r.x0 + 1.5, r.y0 + 0.65, 2.0), "furn_wood")


def bathroom(b, level, r):
    b.put(level, (r.x1 - 1.7, r.y1 - 0.75, 0), (r.x1, r.y1, 0.55), "appliance")
    b.put(level, (r.x0 + 0.05, r.y0 + 0.05, 0), (r.x0 + 0.45, r.y0 + 0.7, 0.42), "appliance")
    b.put(level, (r.x0 + 0.05, r.y0 + 0.05, 0.42), (r.x0 + 0.35, r.y0 + 0.25, 0.8), "appliance", False)
    b.put(level, (r.x0 + 0.9, r.y0 + 0.05, 0), (r.x0 + 1.8, r.y0 + 0.55, 0.85), "counter")


# ---- blueprints ------------------------------------------------------------------------------------------------------------------------

def twostorey_a(seed, mirror=False, ridge="x", cladding=("siding", "brick", "stucco")):
    """A two-storey suburban house: central hall, living room and kitchen on one side, den on the other, four bedrooms upstairs."""
    b = Building("twostorey", seed)
    t = T
    xs = [t, 3.8, 5.4, 6.6, 10.0 - t]          # inner column lines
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
    b.connect(g, "stairs", "utility", 6.2, 0.9)
    b.connect(u, "corridor", "master", 2.6, 0.9)
    b.connect(u, "corridor", "bed2", 7.2, 0.9)
    b.connect(u, "landing", "bed3", 2.4, 0.9)
    b.connect(u, "bath", "bed3", 8.2 - 3.2, 0.9) if False else None
    b.connect(u, "bath", "bed3", (xs[3] + xs[4]) / 2, 0.9)
    b.connect(u, "corridor", "void", 8.7, 0.9)
    b.connect(u, "landing", "void", 4.7 + 0.0, 0.9) if False else None
    b.build_walls()
    b.build_floors()
    b.stairs(g, "stairs", "-y")
    for k, lv in enumerate(b.levels):
        for r in lv["rooms"]:
            {"living": lambda: living_room(b, k, r), "kitchen": lambda: kitchen(b, k, r), "bedroom": lambda: bedroom(b, k, r),
             "bath": lambda: bathroom(b, k, r)}.get(r.kind, lambda: None)()
    porch(b, door_x)
    b.roof_gable(0.0, 10.0, 0.0, 9.5, b.levels[1]["ceil"], ridge)
    b.facade(1, "S", width=1.2, head=2.0)
    b.roof_kind = "shingles"
    b.walls_allowed = list(cladding)
    return b


BLUEPRINTS = {
    "twostorey_a": dict(fn=twostorey_a, type="twostorey", kwargs=dict(seed=11, ridge="x")),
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
        "walls": b.walls_allowed, "roof": b.roof_kind, "interior": True,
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
