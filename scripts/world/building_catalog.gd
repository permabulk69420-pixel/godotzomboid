# Every building model the world can place, described in one common form whatever tool made it: where it stands (footprint in its own
# frame, front facing +z, extending back towards -z), its door, garage, height, and what kind of place it is.
#
# Sources: assets/houses/houses.json (the single-storey houses, written by tools/make_houses.py) and assets/buildings/buildings.json
# (everything else, written by tools/make_buildings.py).
class_name BuildingCatalog
extends RefCounted

const HOUSES_JSON := "res://assets/houses/houses.json"
const BUILDINGS_JSON := "res://assets/buildings/buildings.json"

static var _entries: Array = []
static var _by_key: Dictionary = {}
static var _loaded := false


static func load_all() -> void:
	if _loaded:
		return
	_loaded = true
	var houses = JSON.parse_string(FileAccess.get_file_as_string(HOUSES_JSON))
	if houses is Dictionary:
		for v: Dictionary in houses["variants"]:
			var e := {
				"key": "house_%d" % int(v.id), "type": "house", "file": "res://assets/houses/" + String(v.file),
				"width": v.width, "depth": v.depth, "min_x": v.min_x, "max_x": v.max_x,
				# houses.json measures y away from the street from the front wall; here z points at the street
				"min_z": -float(v.back_y), "max_z": -float(v.front_y),
				"door_x": v.door_x, "garage": v.garage, "porch": v.porch, "height": v.height, "storeys": 1,
				"occluder": v.get("occluder", []), "triangles": v.get("triangles", 0), "walls": ["siding", "brick", "stucco"],
				"roof": "shingles", "lot_min": float(v.max_x) - float(v.min_x) + 5.0, "interior": true,
			}
			_add(e)
	if FileAccess.file_exists(BUILDINGS_JSON):
		var b = JSON.parse_string(FileAccess.get_file_as_string(BUILDINGS_JSON))
		if b is Dictionary:
			for v: Dictionary in b["variants"]:
				_add(v)


static func _add(e: Dictionary) -> void:
	_entries.append(e)
	_by_key[e.key] = e


static func get_entry(key: String) -> Dictionary:
	load_all()
	if not _by_key.has(key):
		push_error("BuildingCatalog: no building '%s'" % key)
		return {}
	return _by_key[key]


static func has_key(key: String) -> bool:
	load_all()
	return _by_key.has(key)


static func of_type(type: String) -> Array:
	load_all()
	var out := []
	for e: Dictionary in _entries:
		if e.type == type:
			out.append(e)
	return out


static func all_entries() -> Array:
	load_all()
	return _entries
