"""Downloads the game's tiling materials from Poly Haven (all CC0) into assets/materials/<name>/.

Each material gets albedo.jpg, normal.jpg (OpenGL convention, as Godot wants) and orm.jpg (Poly Haven's packed
AO / roughness / metalness map, which Godot's ORMMaterial3D reads directly), plus an entry in assets/materials/materials.json
with its real-world size in metres, so the game can tile it at true scale.

Run:  python3 tools/fetch_materials.py            (skips materials already downloaded)
"""
import io
import json
import os
import sys
import urllib.request

from PIL import Image

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "assets", "materials")

# game name: (Poly Haven asset, resolution, rotate 90 degrees?)  - rotation turns vertical planks into horizontal siding
MATERIALS = {
    "siding": ("white_planks_clean", "2k", True),
    "brick": ("red_brick_03", "2k", False),
    "stucco": ("white_stucco_02", "2k", False),
    "shingles": ("grey_roof_01", "2k", False),
    "asphalt": ("asphalt_02", "2k", False),
    "footpath": ("concrete_pavement", "2k", False),
    "driveway": ("concrete_floor_01", "2k", False),
    "lawn": ("leafy_grass", "2k", False),
    "plaster": ("painted_plaster_wall", "2k", False),
    "wood_floor": ("laminate_floor_02", "2k", False),
    "tiles": ("floor_tiles_06", "2k", False),
    "bark": ("bark_brown_02", "1k", False),
    # the wider world: other ground, walls and roofs
    "gravel": ("gravel_floor", "1k", False),
    "dirt": ("park_dirt", "1k", False),
    "paving": ("brick_pavement_02", "1k", False),
    "forest_floor": ("forest_ground_04", "1k", False),
    "dry_grass": ("sparse_grass", "1k", False),
    "mud": ("brown_mud", "1k", False),
    "rock": ("rock_boulder_dry", "1k", False),
    "sand": ("playground_sand", "1k", False),
    "metal_wall": ("corrugated_iron", "1k", False),
    "metal_roof": ("corrugated_iron_02", "1k", False),
    "tile_roof": ("clay_roof_tiles", "1k", False),
    "concrete_wall": ("concrete_wall_004", "1k", False),
    "factory_brick": ("factory_brick", "1k", False),
    "cladding": ("exterior_wall_cladding", "1k", False),
    "concrete_floor": ("concrete_floor_02", "1k", False),
    "checker_tiles": ("checkered_pavement_tiles", "1k", False),
    "shutter": ("painted_metal_shutter", "1k", False),
}

MAPS = {"albedo": "Diffuse", "normal": "nor_gl", "orm": "arm"}


def get(url: str) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": "godotzomboid-asset-fetch/1.0"})   # Poly Haven refuses Python's default
    with urllib.request.urlopen(request, timeout=120) as response:
        return response.read()


def rotate(image: Image.Image, kind: str) -> Image.Image:
    turned = image.rotate(90, expand=True)              # counter-clockwise
    if kind != "normal":
        return turned
    # the normals turn with the picture: (x, y) -> (-y, x)
    r, g, b = turned.split()
    return Image.merge("RGB", (g.point(lambda v: 255 - v), r, b))


def main() -> None:
    os.makedirs(ROOT, exist_ok=True)
    index_path = os.path.join(ROOT, "materials.json")
    index = json.load(open(index_path)) if os.path.exists(index_path) else {}
    for name, (asset, resolution, turn) in MATERIALS.items():
        folder = os.path.join(ROOT, name)
        if name in index and all(os.path.exists(os.path.join(folder, f"{m}.jpg")) for m in MAPS):
            continue
        print(f"{name} <- {asset} ({resolution})", flush=True)
        os.makedirs(folder, exist_ok=True)
        files = json.loads(get(f"https://api.polyhaven.com/files/{asset}"))
        info = json.loads(get(f"https://api.polyhaven.com/info/{asset}"))
        for game_map, ph_map in MAPS.items():
            image = Image.open(io.BytesIO(get(files[ph_map][resolution]["jpg"]["url"]))).convert("RGB")
            if turn:
                image = rotate(image, game_map)
            image.save(os.path.join(folder, f"{game_map}.jpg"), quality=90)
        width_mm, height_mm = info["dimensions"][:2]
        size = [height_mm / 1000.0, width_mm / 1000.0] if turn else [width_mm / 1000.0, height_mm / 1000.0]
        index[name] = {"source": f"https://polyhaven.com/a/{asset}", "size_m": [round(size[0], 3), round(size[1], 3)]}
        json.dump(index, open(index_path, "w"), indent=1, sort_keys=True)
    # the average colour of each material's albedo (sRGB, 0..1): the far-away versions of buildings and ground are drawn in plain
    # colours and need to match what the textures look like from a distance
    for name, entry in index.items():
        if "avg" not in entry:
            small = Image.open(os.path.join(ROOT, name, "albedo.jpg")).convert("RGB").resize((1, 1), Image.BOX)
            entry["avg"] = [round(c / 255.0, 3) for c in small.getpixel((0, 0))]
    json.dump(index, open(index_path, "w"), indent=1, sort_keys=True)
    print("materials ready:", ", ".join(sorted(index)))


if __name__ == "__main__":
    sys.exit(main())
