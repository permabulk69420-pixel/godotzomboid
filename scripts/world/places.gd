# The named places of the world: where to arrive at each district, landmark, water and so on, as plain data in `plan.places`. A place is
# {id, name, kind, pos (a standing spot, Vector2), y (ground height there), facing (the way to look, Vector2), target (the thing itself), tags}.
# Kinds: "start", "district", "landmark" (a building worth a visit), "water", "feature" (a playground, a graveyard, a water tower).
#
# Nothing here is about any one game: a fast-travel menu, a map, quest markers, spawn areas or a dev warp can all read the same list. The standing
# spots are found by search (`stand_near`), so they are always on dry ground and clear of buildings and props.
class_name Places
extends RefCounted

# The buildings worth naming, in the order they are listed.
const LANDMARKS := [
	["church_a", "Church", "church"], ["school_a", "School", "school"], ["school_b", "School", "school"], ["town_hall_a", "Town hall", "town_hall"],
	["fire_station_a", "Fire station", "fire_station"], ["petrol_a", "Petrol station", "petrol_station"], ["supermarket_a", "Supermarket", "supermarket"],
]


# The name of a landmark building, or "" for an ordinary one.
static func landmark_name(key: String) -> String:
	for l: Array in LANDMARKS:
		if l[0] == key:
			return l[1]
	return ""


# The districts are listed in this order (the town centre outwards); any not named here follow in the order they are defined.
const DISTRICT_ORDER := ["old_suburb", "downtown", "apartments", "strip", "industrial", "park", "church_hill", "cul_de_sacs", "estates", "farmland", "lake_country"]


static func build(plan: WorldPlan) -> void:
	plan.places = []
	add(plan, "start", "Maple Street", "start", Vector2(-70.0, 1.5), Vector2.RIGHT, ["start"])
	var ordered: Array = []
	for id: String in DISTRICT_ORDER:
		for d: Dictionary in plan.districts:
			if d.id == id:
				ordered.append(d)
	for d: Dictionary in plan.districts:
		if not ordered.has(d):
			ordered.append(d)
	for d: Dictionary in ordered:
		add(plan, d.id, d.name, "district", d.anchor, null, ["district"])
	_landmarks(plan)
	_waters(plan)
	_features(plan)


# ---- finding somewhere to stand ---------------------------------------------------------------------------------------------------------------

# The nearest spot to `want` where a person can stand: in the world, dry, not on a building or a prop, not steep, and out of the trees if there is
# any open ground to be had within `max_dist`. Spirals outwards; null if there is nowhere.
static func stand_near(plan: WorldPlan, want: Vector2, max_dist: float = 60.0) -> Variant:
	var spot: Variant = _spiral(plan, want, max_dist, false)
	return spot if spot != null else _spiral(plan, want, max_dist, true)


static func _spiral(plan: WorldPlan, want: Vector2, max_dist: float, woods_ok: bool) -> Variant:
	var step := 2.0
	var ring := 0
	while float(ring) * step <= max_dist:
		var count := maxi(1, ring * 8)
		for k in count:
			var p := want + Vector2.from_angle(TAU * k / count + ring * 0.37) * (float(ring) * step)
			if _stand_ok(plan, p) and (woods_ok or plan.surface_at(p.x, p.y) != "woods"):
				return p
		ring += 1
	return null


static func _stand_ok(plan: WorldPlan, p: Vector2) -> bool:
	if absf(p.x) > WorldPlan.HALF - 14.0 or absf(p.y) > WorldPlan.HALF - 14.0:
		return false
	for k in 5:
		var q := p if k == 0 else p + Vector2.from_angle(TAU * (k - 1) / 4.0) * 1.2
		if plan.occ.has(q.x, q.y, OccGrid.BUILDING | OccGrid.WATER | OccGrid.CLEAR):
			return false
	return not plan.is_underwater(p.x, p.y, plan.terrain.height(p.x, p.y), 0.6) and plan.terrain.slope(p.x, p.y, 2.0) < 0.3


# Which way the nearest road runs there (so that arriving, you look down the street), or east if there is none.
static func _road_direction(plan: WorldPlan, p: Vector2) -> Vector2:
	var hit := plan.net.nearest_road_point(p, 40.0)
	if hit.is_empty():
		return Vector2.RIGHT
	var r: Dictionary = plan.net.roads[hit.road]
	return Geo.tangent_at(r.pts, r.cum, float(hit.s), 2.0)


# Adds a place: its standing spot is the nearest one to `want`. `look` is the way to face (a Vector2), or null for down the nearest road.
static func add(plan: WorldPlan, id: String, name: String, kind: String, want: Vector2, look: Variant, tags: Array, radius: float = 60.0) -> void:
	var spot: Variant = stand_near(plan, want, radius)
	if spot == null:
		push_warning("Places: nowhere to stand for '%s' near %s" % [id, want])
		return
	var pos: Vector2 = spot
	var facing: Vector2 = (look as Vector2).normalized() if look is Vector2 and (look as Vector2).length() > 0.01 else _road_direction(plan, pos)
	plan.places.append({"id": id, "name": name, "kind": kind, "pos": pos, "y": plan.terrain.height(pos.x, pos.y), "facing": facing, "target": want,
		"tags": PackedStringArray(tags)})


# ---- what there is ---------------------------------------------------------------------------------------------------------------------------

# The landmark buildings: arrive in front of the door, looking at it. When one kind has several (two supermarkets), the north one comes first.
static func _landmarks(plan: WorldPlan) -> void:
	var done := {}
	for l: Array in LANDMARKS:
		var key: String = l[0]
		var found: Array = plan.buildings().filter(func(b: Dictionary) -> bool: return b.key == key)
		found.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return (a.centre as Vector2).y < (b.centre as Vector2).y)
		for i in found.size():
			var b: Dictionary = found[i]
			var name := String(l[1])
			var id := String(l[2])
			if found.size() > 1:
				name += " (%s)" % ("north" if i == 0 else "south")
				id += "_north" if i == 0 else "_south"
			if done.has(id):
				continue
			done[id] = true
			var door: Vector3 = b.door
			var out: Vector2 = b.door_dir
			add(plan, id, name, "landmark", Vector2(door.x, door.z) + out * 5.5, -out, ["landmark", "building", String(b.type)])


# Lakes and ponds: on the bank, looking at the water.
static func _waters(plan: WorldPlan) -> void:
	for w: Dictionary in plan.waters:
		var c: Vector2 = w.c
		var dir := Vector2(1.0, 0.25).normalized()
		var bank := c
		for k in range(4, int(float(w.r) * 2.0 + 40.0)):
			var q := c + dir * float(k)
			if plan.terrain.height(q.x, q.y) > float(w.level) + 0.9 and not plan.occ.has(q.x, q.y, OccGrid.ROAD | OccGrid.BUILDING | OccGrid.WATER):
				bank = q + dir * 2.0
				break
		add(plan, w.id if w.id != "lake" else "the_lake", w.name, "water", bank, c - bank, ["water", String(w.kind)], 30.0)


# The park's playground, the graveyard and a water tower: the first of each.
static func _features(plan: WorldPlan) -> void:
	for s: Dictionary in plan.sites:
		if s.kind == "sand" and plan.district_at((s.pos as Vector2).x, (s.pos as Vector2).y).id == "park":
			var c: Vector2 = s.pos
			add(plan, "playground", "Playground", "feature", c + Vector2(0.0, 14.0), -Vector2(0.0, 1.0), ["feature"], 30.0)
			break
	for entry: Array in [["tombstone_a", "graveyard", "Graveyard"], ["water_tower", "water_tower", "Water tower"]]:
		for pr: Dictionary in plan.props:
			if pr.k == entry[0]:
				var q := Vector2((pr.p as Vector3).x, (pr.p as Vector3).z)
				add(plan, entry[1], entry[2], "feature", q + Vector2(0.0, 12.0), -Vector2(0.0, 1.0), ["feature"], 30.0)
				break
