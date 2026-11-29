# The small things from assets/props/props.glb (street furniture, playground gear, yard clutter, rocks, tombstones, farm and lake pieces, the
# water tower and silo), unpacked for merging into a chunk's "painted" mesh. Each prop is built from named paints (p_wood, p_metal ...) that
# map to palette colours here; "p_main" is the one colour that is chosen per instance (a container's paint, a hydrant's cap).
#
# load_info() reads only the JSON (sizes, collision) and is safe anywhere; load_meshes() reads geometry back from the rendering server, so
# it must run on the main thread at start-up. Workers only read.
class_name PropKit
extends RefCounted

const GLB := "res://assets/props/props.glb"
const JSON_PATH := "res://assets/props/props.json"

const COLOURS := {
	"p_metal": Color(0.42, 0.44, 0.47), "p_wood": Color(0.34, 0.24, 0.15), "p_red": Color(0.42, 0.05, 0.04), "p_white": Color(0.78, 0.78, 0.74),
	"p_yellow": Color(0.80, 0.62, 0.10), "p_green": Color(0.13, 0.28, 0.17), "p_blue": Color(0.12, 0.22, 0.44), "p_dark": Color(0.10, 0.10, 0.11),
	"p_concrete": Color(0.55, 0.53, 0.50), "p_stone": Color(0.48, 0.48, 0.46), "p_plastic": Color(0.20, 0.45, 0.25), "p_glass": Color(0.17, 0.23, 0.27),
	"p_straw": Color(0.72, 0.60, 0.30), "p_rust": Color(0.45, 0.24, 0.14), "p_orange": Color(0.88, 0.45, 0.10),
}
const DEFAULT_MAIN := Color(0.55, 0.15, 0.10)
# the per-instance "p_main" colours, by what the prop is
const MAIN_COLOURS := {
	"hydrant": [Color(0.60, 0.07, 0.05), Color(0.60, 0.07, 0.05), Color(0.80, 0.62, 0.10)],
	"mailbox": [Color(0.15, 0.25, 0.45), Color(0.30, 0.30, 0.32), Color(0.45, 0.12, 0.10), Color(0.15, 0.30, 0.20)],
	"dumpster": [Color(0.14, 0.30, 0.18), Color(0.14, 0.30, 0.18), Color(0.16, 0.24, 0.40), Color(0.32, 0.32, 0.34)],
	"container": [Color(0.55, 0.14, 0.10), Color(0.12, 0.25, 0.50), Color(0.15, 0.36, 0.22), Color(0.55, 0.57, 0.58), Color(0.78, 0.40, 0.10), Color(0.82, 0.82, 0.78), Color(0.45, 0.24, 0.14)],
	"play": [Color(0.78, 0.15, 0.12), Color(0.15, 0.35, 0.65), Color(0.88, 0.70, 0.12), Color(0.18, 0.50, 0.28)],
	"barrel": [Color(0.12, 0.25, 0.50), Color(0.55, 0.14, 0.10), Color(0.15, 0.36, 0.22), Color(0.30, 0.30, 0.32), Color(0.45, 0.24, 0.14)],
	"boat": [Color(0.85, 0.85, 0.82), Color(0.15, 0.30, 0.50), Color(0.16, 0.36, 0.24), Color(0.62, 0.15, 0.12)],
	"tower": [Color(0.72, 0.74, 0.76), Color(0.60, 0.68, 0.74), Color(0.78, 0.76, 0.70)],
	"signal": [Color(0.30, 0.30, 0.32)],
	"stop": [Color(0.36, 0.03, 0.025)],
	"bus": [Color(0.15, 0.30, 0.52), Color(0.55, 0.14, 0.10), Color(0.16, 0.36, 0.24)],
	"pole": [Color(0.40, 0.28, 0.18)],
	"bench": [Color(0.20, 0.30, 0.22)],
	"other": [Color(0.55, 0.15, 0.10)],
}
# which of those a prop uses
const MAIN_KIND := {
	"hydrant": "hydrant", "mailbox": "mailbox", "dumpster": "dumpster", "container": "container", "swing_set": "play", "slide": "play", "seesaw": "play",
	"barrel": "barrel", "boat": "boat", "water_tower": "tower", "silo": "tower", "traffic_light": "signal", "stop_sign": "stop", "bus_stop": "bus",
	"gas_pump": "play", "hay_bale": "other",
}

static var info: Dictionary = {}                 # prop name -> {size [x, y, z], min, solid ("box"/"cyl"/"none"), box, radius, height, triangles}
static var packed: Dictionary = {}               # prop name -> {surface name -> plain arrays}
static var _info_loaded := false
static var _meshes_loaded := false


static func load_info() -> void:
	if _info_loaded:
		return
	_info_loaded = true
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(JSON_PATH))
	if not (parsed is Dictionary):
		push_error("PropKit: cannot read " + JSON_PATH)
		return
	for e: Dictionary in (parsed as Dictionary)["props"]:
		info[e.name] = e


static func load_meshes() -> void:
	if _meshes_loaded:
		return
	_meshes_loaded = true
	load_info()
	var scene := load(GLB) as PackedScene
	if scene == null:
		push_error("PropKit: cannot load " + GLB)
		return
	var root: Node = scene.instantiate()
	for name: String in info:
		var node := root.find_child("prop_" + name, true, false) as MeshInstance3D
		if node == null:
			push_error("PropKit: no '%s' in the model" % name)
			continue
		var surfaces := {}
		for i in node.mesh.get_surface_count():
			var source := node.mesh.surface_get_material(i)
			var surface_name := (source.resource_name if source != null else "").get_slice(".", 0)
			var arrays := BuildingKit._pack(node.mesh.surface_get_arrays(i), Transform3D())
			if surfaces.has(surface_name):
				BuildingKit._append(surfaces[surface_name], arrays)
			else:
				surfaces[surface_name] = arrays
		packed[name] = surfaces
	root.free()


static func load_all() -> void:
	load_info()
	load_meshes()


# Every colour a prop can be painted with, registered before the palette is frozen.
static func register_palette() -> void:
	for c: Color in COLOURS.values():
		TintPalette.index_of(c)
	TintPalette.index_of(DEFAULT_MAIN)
	for list: Array in MAIN_COLOURS.values():
		for c: Color in list:
			TintPalette.index_of(c)


# A random "p_main" palette index for this prop.
static func main_tint(kind: String, rng: RandomNumberGenerator) -> int:
	var list: Array = MAIN_COLOURS[MAIN_KIND.get(kind, "other")]
	return TintPalette.index_of(list[rng.randi_range(0, list.size() - 1)])


# Merge a prop into a batch, placed by `xf`; `main` is the palette index for its "p_main" paint.
static func add(batch: MeshBatch, kind: String, xf: Transform3D, main: int) -> void:
	var surfaces: Dictionary = packed.get(kind, {})
	for surface_name: String in surfaces:
		var tint: int = main if surface_name == "p_main" else TintPalette.index_of(COLOURS.get(surface_name, Color(0.5, 0.5, 0.5)))
		batch.append_mesh(surfaces[surface_name], xf, tint)


# The collision box of a prop in its own (Godot) frame: [centre, size], or null if it has none or is round.
static func box_of(kind: String) -> Variant:
	var e: Dictionary = info.get(kind, {})
	if e.get("solid", "none") != "box":
		return null
	var b: Array = e.box
	var mn: Array = e.min
	var sz: Array = e.size
	# the model is in Blender axes (x, y, z up, front -y); Godot's are (x, z, -y)
	var centre := Vector3(float(mn[0]) + float(sz[0]) * 0.5, float(mn[2]) + float(b[2]) * 0.5, -(float(mn[1]) + float(sz[1]) * 0.5))
	return [centre, Vector3(float(b[0]), float(b[2]), float(b[1]))]


# How far a prop reaches from its origin, for keeping other things clear of it.
static func reach(kind: String) -> float:
	var e: Dictionary = info.get(kind, {})
	var sz: Array = e.get("size", [1.0, 1.0, 1.0])
	return maxf(float(sz[0]), float(sz[1])) * 0.5
