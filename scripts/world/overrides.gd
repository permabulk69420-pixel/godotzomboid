# Hand edits on top of the generated world, kept in a data file so that regenerating (a new seed, a changed generator) never loses them and a game can
# dress the world without touching generator code. The file is res://assets/world/overrides.json, and it is optional: no file, no edits.
#
#   {
#     "props":        [{"k": "bench", "x": 12.0, "z": -40.0, "yaw": 1.57}],               add a prop (a kind from assets/props/props.json; y optional)
#     "remove_props": [{"x": 12.0, "z": -40.0, "r": 3.0, "k": "bench"}],                  remove the props of kind k (any kind if "k" is left out) within r metres
#     "places":       [{"id": "camp", "name": "The camp", "x": 0.0, "z": 0.0, "look": [1.0, 0.0], "kind": "feature"}]   add a named place (it is moved to the nearest
#   }                                                                                    standing spot; "look" is the way to face)
#
# Positions are world metres (x east, z south); props stand on the ground there unless "y" is given. Edits are applied after the generator has placed
# everything, in the order: removals, props, places.
class_name Overrides
extends RefCounted

const PATH := "res://assets/world/overrides.json"


# The contents of the file, or {} if there is none (or it is not a JSON object).
static func load_file() -> Dictionary:
	if not FileAccess.file_exists(PATH):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
	if not (parsed is Dictionary):
		push_error("Overrides: %s is not a JSON object" % PATH)
		return {}
	return parsed as Dictionary


# The removals and additions of props. Call once the generator has placed everything, before the plan's chunk index is made. Returns the edits made.
static func apply_props(plan: WorldPlan, data: Dictionary) -> int:
	var edits := 0
	PropKit.load_info()
	for r: Dictionary in data.get("remove_props", []):
		var centre := Vector2(float(r.x), float(r.z))
		var radius := float(r.get("r", 1.0))
		var kind: String = r.get("k", "")
		var keep: Array = []
		for p: Dictionary in plan.props:
			var at := Vector2((p.p as Vector3).x, (p.p as Vector3).z)
			if at.distance_to(centre) <= radius and (kind == "" or p.k == kind):
				edits += 1
			else:
				keep.append(p)
		plan.props = keep
	for p: Dictionary in data.get("props", []):
		var kind2: String = p.k
		if not PropKit.info.has(kind2):
			push_warning("Overrides: no prop called '%s'" % kind2)
			continue
		var x := float(p.x)
		var z := float(p.z)
		var y := float(p.y) if p.has("y") else plan.terrain.height(x, z)
		plan.add_prop(kind2, Vector3(x, y, z), float(p.get("yaw", 0.0)))
		edits += 1
	return edits


# The places of the file, added to plan.places (call after Places.build).
static func apply_places(plan: WorldPlan, data: Dictionary) -> int:
	var edits := 0
	for p: Dictionary in data.get("places", []):
		var look: Variant = null
		if p.has("look"):
			look = Vector2(float(p.look[0]), float(p.look[1]))
		Places.add(plan, String(p.id), String(p.get("name", p.id)), String(p.get("kind", "feature")), Vector2(float(p.x), float(p.z)), look, p.get("tags", ["override"]))
		edits += 1
	return edits
