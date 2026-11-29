# Puts the small things in the world by rule, once the roads, lots and buildings are known: fire hydrants and utility poles (with their
# wires) along the roads, stop signs and traffic lights where roads meet, benches and bus shelters in town, mailboxes at the houses,
# dumpsters, containers and lamps at the shops and works, a school's flagpole and playground, the church's graveyard, the farms' silos and
# bales, the lakeside docks and boats, the water towers, and the park's playground and furniture.
#
# Everything is plain data in plan.props ({k, p, y, t, far}) and plan.wires, deterministic from the world seed.
class_name PropPlacer
extends RefCounted

const BLOCK_ANY := OccGrid.ROAD | OccGrid.BUILDING | OccGrid.LOT | OccGrid.WATER | OccGrid.PAVED | OccGrid.CLEAR


static func place_all(plan: WorldPlan) -> void:
	PropKit.load_info()
	var rng := RandomNumberGenerator.new()
	rng.seed = plan.seed_value * 6151 + 5
	_roadside(plan, rng)
	_junctions(plan, rng)
	_lots(plan, rng)
	_landmarks(plan, rng)
	_park(plan, rng)
	_ponds(plan, rng)


# ---- helpers -----------------------------------------------------------------------------------------------------------------------------

static func _facing(dir: Vector2) -> float:
	return atan2(dir.x, dir.y)


# The point at arc length s along a road and `lateral` metres to its "left" (this world's right-hand side of the direction of travel).
static func _road_frame(plan: WorldPlan, r: Dictionary, s: float, lateral: float) -> Dictionary:
	var p := Geo.point_at(r.pts, r.cum, s)
	var t := Geo.tangent_at(r.pts, r.cum, s, 2.0)
	var left := Geo.left_of(t)
	return {"p": p + left * lateral, "t": t, "left": left, "y": plan.net.height_at(r.id, s)}


# Clear of driveways, buildings and water?
static func _free(plan: WorldPlan, p: Vector2, radius: float) -> bool:
	for k: Dictionary in plan.keepouts:
		if (k.p as Vector2).distance_to(p) < float(k.r) + radius:
			return false
	if plan.occ.has(p.x, p.y, OccGrid.BUILDING | OccGrid.WATER):
		return false
	return plan.creek_distance(p) > float(plan.creek.half) + 3.0 if not plan.creek.is_empty() else true


static func _put(plan: WorldPlan, rng: RandomNumberGenerator, kind: String, p: Vector2, yaw: float, y: float = INF, far: bool = false) -> int:
	var ground := plan.terrain.height(p.x, p.y) if y == INF else y
	var tint := PropKit.main_tint(kind, rng) if PropKit.MAIN_KIND.has(kind) else -1
	var idx := plan.add_prop(kind, Vector3(p.x, ground, p.y), yaw, tint, far)
	var reach := PropKit.reach(kind)
	if reach >= 1.0:
		plan.occ.stamp_disc(p, reach, OccGrid.CLEAR)
	return idx


static func _inside(lot: Dictionary, p: Vector2) -> bool:
	return Geometry2D.is_point_in_polygon(p, lot.quad)


# ---- along the roads ------------------------------------------------------------------------------------------------------------------

static func _roadside(plan: WorldPlan, rng: RandomNumberGenerator) -> void:
	for r: Dictionary in plan.net.roads:
		var kind: String = r.kind
		var profile: Dictionary = RoadProfiles.PROFILES[kind]
		var side: Array = profile.side
		var half: float = profile.half
		var verge := (float(side[2][0]) + float(side[3][0])) * 0.5
		var verge_y := float(side[3][1])
		var s_lo := float(r.trim[0]) + 7.0
		var s_hi := float(r.len) - float(r.trim[1]) - 7.0
		if s_hi - s_lo < 12.0:
			continue
		# fire hydrants in the verge, every 75-115 m
		if kind in ["local", "collector", "main", "arterial"]:
			var s := s_lo + rng.randf_range(10.0, 50.0)
			while s < s_hi:
				var sgn := 1.0 if rng.randf() < 0.5 else -1.0
				var f := _road_frame(plan, r, s, sgn * verge)
				if _free(plan, f.p, 1.2):
					_put(plan, rng, "hydrant", f.p, _facing(-(f.left as Vector2) * sgn), float(f.y) + verge_y)
				s += rng.randf_range(75.0, 115.0)
		# utility poles and their wires: along the big roads on one side, along every alley
		if kind in ["collector", "arterial", "alley"]:
			var lateral: float = float(profile.corridor) - 0.7 if kind != "alley" else half + 0.35
			var sgn2 := 1.0 if Geo.hash01(r.id, 3, plan.seed_value) < 0.5 else -1.0
			var spacing := 42.0 if kind != "alley" else 36.0
			var s2 := s_lo + 6.0
			var prev := -1
			var k := 0
			while s2 < s_hi:
				var f2 := _road_frame(plan, r, s2, sgn2 * lateral)
				if _free(plan, f2.p, 1.5):
					var axis: Vector2 = f2.left                                     # the crossarm lies across the road
					var y2: float = float(f2.y) + (verge_y if kind != "alley" else 0.0)
					var idx := _put(plan, rng, "utility_pole_t" if k % 4 == 1 else "utility_pole", f2.p, atan2(-axis.y, axis.x), y2)
					if prev >= 0:
						_span(plan, prev, idx)
					prev = idx
				else:
					prev = -1
				k += 1
				s2 += spacing
		# the alleys behind the houses are where the rubbish ends up: bags, bins, the odd crate
		if kind == "alley":
			var s4 := s_lo + rng.randf_range(4.0, 20.0)
			while s4 < s_hi:
				var sgn4 := 1.0 if rng.randf() < 0.5 else -1.0
				var f4 := _road_frame(plan, r, s4, sgn4 * (half + 0.6))
				if _free(plan, f4.p, 1.0):
					var pick := rng.randf()
					var kind4 := "trash_bags" if pick < 0.5 else ("trash_can" if pick < 0.8 else ("crate" if pick < 0.92 else "pallet"))
					_put(plan, rng, kind4, f4.p, rng.randf() * TAU, float(f4.y))
				s4 += rng.randf_range(24.0, 55.0)
		# benches, bins and bus shelters on the shopping street and the collectors
		if kind == "main" or kind == "collector":
			var s3 := s_lo + rng.randf_range(6.0, 20.0)
			var n := 0
			while s3 < s_hi:
				var sgn3 := 1.0 if rng.randf() < 0.5 else -1.0
				var lat: float = half + 1.9 if kind == "main" else (float(side[3][0]) + float(side[4][0])) * 0.5
				var f3 := _road_frame(plan, r, s3, sgn3 * lat)
				var to_road: Vector2 = -(f3.left as Vector2) * sgn3
				if _free(plan, f3.p, 1.5):
					if kind == "main":
						_put(plan, rng, "bench", f3.p, _facing(to_road), float(f3.y) + verge_y)
						if n % 3 == 0:
							var q: Vector2 = f3.p + (f3.t as Vector2) * 1.6
							_put(plan, rng, "trash_can", q, 0.0, float(f3.y) + verge_y)
					elif rng.randf() < 0.22:
						var bus := _put(plan, rng, "bus_stop", f3.p, _facing(to_road), float(f3.y) + verge_y)
						plan.props[bus].t = PropKit.main_tint("bus_stop", rng)
				n += 1
				s3 += rng.randf_range(30.0, 46.0) if kind == "main" else rng.randf_range(160.0, 260.0)


# A span of three wires between two poles, sagging in the middle.
static func _span(plan: WorldPlan, ia: int, ib: int) -> void:
	var a: Dictionary = plan.props[ia]
	var b: Dictionary = plan.props[ib]
	for w in 3:
		var off := (w - 1) * 0.95
		var pa: Vector3 = (a.p as Vector3) + Vector3(cos(float(a.y)), 0.0, -sin(float(a.y))) * off + Vector3(0.0, 9.05, 0.0)
		var pb: Vector3 = (b.p as Vector3) + Vector3(cos(float(b.y)), 0.0, -sin(float(b.y))) * off + Vector3(0.0, 9.05, 0.0)
		var n := maxi(3, int(ceil(pa.distance_to(pb) / 7.0)))
		var sag := 0.012 * pa.distance_to(pb)
		var pts := PackedVector3Array()
		for k in n + 1:
			var t := float(k) / n
			var q := pa.lerp(pb, t)
			q.y -= sag * 4.0 * t * (1.0 - t)
			pts.append(q)
		plan.wires.append({"pts": pts})


# ---- where roads meet -----------------------------------------------------------------------------------------------------------------

static func _junctions(plan: WorldPlan, rng: RandomNumberGenerator) -> void:
	for n: Dictionary in plan.net.nodes:
		if n.edges.size() < 3:
			continue
		var has_main := false
		for e: Dictionary in n.edges:
			if plan.net.roads[e.road].kind == "main":
				has_main = true
		for e: Dictionary in n.edges:
			var r: Dictionary = plan.net.roads[e.road]
			if r.kind in ["path", "track", "alley", "lane"]:
				continue
			var secs: PackedFloat32Array = r.sec_s
			if secs.size() < 2:
				continue
			var end: int = e.end
			var away := 1.0 if end == 0 else -1.0
			var s_edge: float = secs[0] if end == 0 else secs[secs.size() - 1]
			var profile: Dictionary = RoadProfiles.PROFILES[r.kind]
			var side: Array = profile.side
			var approach := -1.0 if end == 0 else 1.0                 # the side oncoming traffic keeps to
			if has_main and r.kind in ["main", "collector", "arterial"]:
				var f := _road_frame(plan, r, s_edge + away * 0.6, approach * (float(profile.half) + 0.8))
				if _free(plan, f.p, 1.0):
					_put(plan, rng, "traffic_light", f.p, _facing((f.t as Vector2) * away), float(f.y) + float(side[3][1]))
			elif plan.net.gives_way(r.id, n.id):
				var verge := (float(side[2][0]) + float(side[3][0])) * 0.5
				var f2 := _road_frame(plan, r, s_edge + away * 1.6, approach * verge)
				if _free(plan, f2.p, 0.8):
					_put(plan, rng, "stop_sign", f2.p, _facing((f2.t as Vector2) * away), float(f2.y) + float(side[3][1]))


# ---- on the lots ----------------------------------------------------------------------------------------------------------------------

static func _lots(plan: WorldPlan, rng: RandomNumberGenerator) -> void:
	for lot: Dictionary in plan.lots:
		if lot.building == "":
			continue
		var entry := BuildingCatalog.get_entry(lot.building)
		var lr := RandomNumberGenerator.new()
		lr.seed = plan.seed_value * 7727 + int(lot.id) * 131
		var quad: PackedVector2Array = lot.quad
		var axis: Vector2 = lot.axis
		var face: Vector2 = lot.face
		var into: Vector2 = -face
		var origin: Vector2 = lot.origin
		var xaxis: Vector2 = lot.xaxis
		var front_mid := (quad[0] + quad[1]) * 0.5
		var hw: float = lot.hw
		var type: String = entry.get("type", "house")
		var min_z: float = entry.min_z
		var back := origin + into * (-min_z)                                  # the middle of the building's back wall, roughly
		var cx := origin + xaxis * ((float(entry.min_x) + float(entry.max_x)) * 0.5)
		match type:
			"house", "bungalow", "twostorey", "cabin":
				if lot.yard == "lawn" and not lot.urban:
					_mailbox(plan, lr, lot, front_mid, axis, into, hw)
				if type == "cabin" and lot.zone == "lake":
					_dock(plan, lr, lot)
			"shop", "diner":
				if lr.randf() < 0.55:
					var p := cx + xaxis * (float(entry.max_x) - float(entry.min_x) + 3.0) * 0.5 + into * (-min_z + 3.0)
					if _inside(lot, p) and _free(plan, p, 1.5):
						_put(plan, lr, "dumpster", p, _facing(face))
			"apartment", "strip", "supermarket":
				_lamps(plan, lr, lot, front_mid, axis, into, hw)
				for k in lr.randi_range(1, 2):
					var p2 := cx + xaxis * ((lr.randf() - 0.5) * (float(entry.max_x) - float(entry.min_x) - 6.0)) + into * (-min_z + 3.2)
					if _inside(lot, p2) and _free(plan, p2, 1.5):
						_put(plan, lr, "dumpster", p2, _facing(face))
				if type == "apartment":
					var p3 := front_mid + into * (float(lot.setback) - 2.0) + axis * (hw * 0.7)
					_put(plan, lr, "bench", p3, _facing(face)) if _free(plan, p3, 1.0) else null
			"warehouse":
				_works_yard(plan, lr, lot, entry, front_mid, axis, into, hw, cx, xaxis)
			"school":
				_school(plan, lr, lot, entry, front_mid, axis, into, hw, origin, xaxis, face)
			"church":
				_graveyard(plan, lr, lot, entry, origin, xaxis, into)
			"barn":
				_farmyard(plan, lr, lot, entry, origin, xaxis, into, face)
			"petrol":
				_lamps(plan, lr, lot, front_mid, axis, into, hw)
			"town_hall":
				_lamps(plan, lr, lot, front_mid, axis, into, hw)
				var door_th := origin + xaxis * float(entry.door_x)
				_put(plan, lr, "flagpole", door_th + xaxis * 9.0 + into * -7.0, 0.0)
				for sgn_th: float in [-1.0, 1.0]:
					var bp: Vector2 = door_th + xaxis * sgn_th * 6.5 + into * -4.0
					if _inside(lot, bp) and _free(plan, bp, 1.0):
						_put(plan, lr, "bench", bp, _facing(face))
			"fire_station":
				_lamps(plan, lr, lot, front_mid, axis, into, hw)
				_put(plan, lr, "flagpole", origin + xaxis * (float(entry.max_x) + 2.5) + into * -3.0, 0.0)


static func _mailbox(plan: WorldPlan, lr: RandomNumberGenerator, lot: Dictionary, front_mid: Vector2, axis: Vector2, into: Vector2, hw: float) -> void:
	var sgn := 1.0 if lr.randf() < 0.5 else -1.0
	for attempt in 2:
		var p := front_mid + into * 0.7 + axis * sgn * (hw - 2.0)
		if _free(plan, p, 1.0) and _inside(lot, p):
			_put(plan, lr, "mailbox", p, _facing(lot.face))
			return
		sgn = -sgn


static func _lamps(plan: WorldPlan, lr: RandomNumberGenerator, lot: Dictionary, front_mid: Vector2, axis: Vector2, into: Vector2, hw: float) -> void:
	if float(lot.setback) < 9.0:
		return
	for sgn: float in [-1.0, 1.0]:
		var p: Vector2 = front_mid + into * (float(lot.setback) * 0.42) + axis * sgn * hw * 0.55
		if _inside(lot, p):
			_put(plan, lr, "lamp", p, _facing(into) + (PI if sgn > 0.0 else 0.0))


static func _works_yard(plan: WorldPlan, lr: RandomNumberGenerator, lot: Dictionary, entry: Dictionary, front_mid: Vector2, axis: Vector2, into: Vector2, hw: float,
		cx: Vector2, xaxis: Vector2) -> void:
	_lamps(plan, lr, lot, front_mid, axis, into, hw)
	var setback: float = lot.setback
	# containers in a row along one side of the yard, one or two high
	if lr.randf() < 0.7 and setback > 9.0:
		var side := 1.0 if lr.randf() < 0.5 else -1.0
		var count := lr.randi_range(1, 4)
		var depth := 3.2 + lr.randf() * 1.5
		for i in count:
			var p := front_mid + into * depth + axis * side * (hw - 4.5 - 6.4 * i)
			if not _inside(lot, p) or not _free(plan, p, 3.0):
				break
			var yaw := atan2(-axis.y, axis.x)
			var main := PropKit.main_tint("container", lr)
			plan.props.append({"k": "container", "p": Vector3(p.x, plan.terrain.height(p.x, p.y), p.y), "y": yaw, "t": main, "far": false})
			plan.occ.stamp_disc(p, 3.2, OccGrid.CLEAR)
			if lr.randf() < 0.4:
				plan.props.append({"k": "container", "p": Vector3(p.x, plan.terrain.height(p.x, p.y) + 2.62, p.y), "y": yaw + lr.randf_range(-0.03, 0.03),
					"t": PropKit.main_tint("container", lr), "far": false})
	# a cluster of barrels, a stack of pallets, a few tyres, a dumpster
	for item in [["barrel", 4], ["pallet", 2], ["tyres", 1], ["crate", 3]]:
		if lr.randf() < 0.55 and setback > 7.0:
			var c := front_mid + into * (setback - 3.5) + axis * lr.randf_range(-hw * 0.6, hw * 0.6)
			for k in lr.randi_range(1, int(item[1])):
				var q := c + Vector2(lr.randf_range(-1.0, 1.0), lr.randf_range(-1.0, 1.0))
				if _inside(lot, q) and _free(plan, q, 0.6):
					_put(plan, lr, item[0], q, lr.randf() * TAU)
	if lr.randf() < 0.6:
		var d := cx + xaxis * (float(entry.max_x) - float(entry.min_x) + 4.0) * 0.5 + into * (-float(entry.min_z) * 0.5)
		if _inside(lot, d) and _free(plan, d, 1.5):
			_put(plan, lr, "dumpster", d, atan2(-axis.y, axis.x) + PI * 0.5)


static func _school(plan: WorldPlan, lr: RandomNumberGenerator, lot: Dictionary, entry: Dictionary, front_mid: Vector2, axis: Vector2, into: Vector2, hw: float,
		origin: Vector2, xaxis: Vector2, face: Vector2) -> void:
	_lamps(plan, lr, lot, front_mid, axis, into, hw)
	var door := origin + xaxis * float(entry.door_x)
	var pole := door + xaxis * 7.0 + into * -6.0
	_put(plan, lr, "flagpole", pole, 0.0)
	# the playground behind the building
	var behind := origin + xaxis * (float(entry.min_x) + 9.0) + into * (-float(entry.min_z) + 7.0)
	var items := [["swing_set", 0.0, 0.0], ["slide", 7.5, 0.0], ["seesaw", 0.0, 6.0], ["bench", 8.0, 5.5]]
	var placed := 0
	for it: Array in items:
		var p: Vector2 = behind + xaxis * float(it[1]) + into * float(it[2])
		if _inside(lot, p) and _free(plan, p, 2.0):
			_put(plan, lr, it[0], p, _facing(face))
			placed += 1
	if placed > 0:
		plan.add_site({"kind": "sand", "pos": behind + xaxis * 4.0 + into * 2.0, "radius": 9.0})


static func _graveyard(plan: WorldPlan, lr: RandomNumberGenerator, lot: Dictionary, entry: Dictionary, origin: Vector2, xaxis: Vector2, into: Vector2) -> void:
	var cx := origin + xaxis * ((float(entry.min_x) + float(entry.max_x)) * 0.5)
	var start := -float(entry.min_z) + 3.5
	var kinds := ["tombstone_a", "tombstone_a", "tombstone_b", "tombstone_c"]
	for j in 8:
		for i in range(-5, 6):
			if lr.randf() < 0.28:
				continue                                              # a gap: a stone fallen, a grave never marked
			var p := cx + xaxis * (i * 2.3 + lr.randf_range(-0.3, 0.3)) + into * (start + j * 2.6 + lr.randf_range(-0.3, 0.3))
			if _inside(lot, p) and _free(plan, p, 0.5):
				_put(plan, lr, kinds[lr.randi_range(0, kinds.size() - 1)], p, atan2(-into.x, -into.y) + lr.randf_range(-0.12, 0.12))


static func _farmyard(plan: WorldPlan, lr: RandomNumberGenerator, lot: Dictionary, entry: Dictionary, origin: Vector2, xaxis: Vector2, into: Vector2, face: Vector2) -> void:
	if lr.randf() < 0.75:
		var side := 1.0 if lr.randf() < 0.5 else -1.0
		var edge := float(entry.max_x) + 5.0 if side > 0.0 else float(entry.min_x) - 5.0
		var p := origin + xaxis * edge + into * (-float(entry.min_z) * 0.45)
		if _inside(lot, p) and _free(plan, p, 3.5):
			_put(plan, lr, "silo", p, lr.randf() * TAU, INF, true)
	# round bales out in the field behind and beside, square ones stacked at the door
	for k in lr.randi_range(2, 7):
		var q := origin + xaxis * lr.randf_range(float(entry.min_x) - 14.0, float(entry.max_x) + 14.0) + into * lr.randf_range(-float(entry.min_z) * 0.3, -float(entry.min_z) + 14.0)
		if _inside(lot, q) and _free(plan, q, 1.6):
			_put(plan, lr, "hay_bale", q, lr.randf() * TAU)
	var door := origin + xaxis * float(entry.door_x)
	for k in lr.randi_range(0, 4):
		var q2 := door + xaxis * (3.2 + (k % 2) * 1.1) + into * (-2.0 + (k / 2) * 0.5)
		if _inside(lot, q2) and _free(plan, q2, 0.8):
			_put(plan, lr, "hay_square", q2, _facing(face) + lr.randf_range(-0.1, 0.1))


# A dock reaching into the lake from a cabin's lot, with a boat tied beside it.
static func _dock(plan: WorldPlan, lr: RandomNumberGenerator, lot: Dictionary) -> void:
	if plan.lake.is_empty() or lr.randf() > 0.7:
		return
	var from: Vector2 = lot.centre
	var lake_c: Vector2 = plan.lake.c
	var dir := (lake_c - from).normalized()
	var level: float = plan.lake.level
	var prev := from
	for k in range(1, 40):
		var q := from + dir * (k * 3.0)
		if plan.terrain.height(q.x, q.y) < level + 0.05:
			if k > 38 or plan.occ.has(prev.x, prev.y, OccGrid.BUILDING | OccGrid.ROAD):
				return
			var shore := prev
			# the dock runs out from the shore along `dir`; its model runs along y (front is -y), so turn it to lie along dir
			var yaw := atan2(dir.x, dir.y) + PI
			_put(plan, lr, "dock", shore + dir * 2.2, yaw, level + 0.0)
			var boat := shore + dir * 1.0 + Vector2(-dir.y, dir.x) * 2.6
			_put(plan, lr, "boat", boat, lr.randf() * TAU, plan.terrain.height(boat.x, boat.y))
			return
		prev = q


# The last wet point and the first dry point walking from the middle of a water out along `dir`: {wet, dry}, or {} if the ground never rises.
static func _shoreline(plan: WorldPlan, c: Vector2, dir: Vector2, level: float, reach: float) -> Dictionary:
	var prev := c
	var step := 0.5
	for k in range(1, int(reach * 2.0 / step)):
		var q := c + dir * (k * step)
		if plan.terrain.height(q.x, q.y) > level + 0.05:
			return {"wet": prev, "dry": q}
		prev = q
	return {}


# What a pond has on its bank: a bench looking at the water, and on every other pond a short jetty.
static func _ponds(plan: WorldPlan, rng: RandomNumberGenerator) -> void:
	var index := 0
	for w: Dictionary in plan.waters:
		if w.kind != "pond":
			continue
		var c: Vector2 = w.c
		var level: float = w.level
		var placed_bench := false
		var placed_dock := index % 2 == 1
		for attempt in 12:
			var dir := Vector2.from_angle(rng.randf() * TAU)
			var shore := _shoreline(plan, c, dir, level, float(w.r) + 14.0)
			if shore.is_empty():
				continue
			var dry: Vector2 = shore.dry
			if not placed_bench:
				for extra in [1.0, 2.0, 3.0, 4.5]:
					var q := dry + dir * float(extra)
					if plan.terrain.height(q.x, q.y) >= level + 0.9 and _free(plan, q, 1.0) and not plan.occ.has(q.x, q.y, BLOCK_ANY):
						_put(plan, rng, "bench", q, _facing(-dir))
						placed_bench = true
						break
			elif not placed_dock and not plan.occ.has(dry.x, dry.y, OccGrid.BUILDING | OccGrid.ROAD):
				var wet: Vector2 = shore.wet
				_put(plan, rng, "dock", wet + dir * 2.0, atan2(dir.x, dir.y) + PI, level)
				placed_dock = true
			if placed_bench and placed_dock:
				break
		index += 1


# ---- landmarks and the park -----------------------------------------------------------------------------------------------------------

# The nearest spot to `target` that is clear and level: nothing built, roaded, claimed or wet within `radius`.
static func find_clear_spot(plan: WorldPlan, target: Vector2, radius: float, max_distance: float) -> Variant:
	var step := 6.0
	var ring := 0
	while ring * step <= max_distance:
		var count := maxi(1, ring * 6)
		for k in count:
			var p := target + Vector2.from_angle(TAU * k / count) * (ring * step)
			if _clear_disc(plan, p, radius):
				return p
		ring += 1
	return null


static func _clear_disc(plan: WorldPlan, p: Vector2, radius: float) -> bool:
	if absf(p.x) > WorldPlan.HALF - radius - 8.0 or absf(p.y) > WorldPlan.HALF - radius - 8.0:
		return false
	for k in 9:
		var q := p if k == 0 else p + Vector2.from_angle(TAU * (k - 1) / 8.0) * radius
		if plan.occ.has(q.x, q.y, BLOCK_ANY):
			return false
	return plan.terrain.slope(p.x, p.y, 4.0) < 0.07


static func _landmarks(plan: WorldPlan, rng: RandomNumberGenerator) -> void:
	for target: Vector2 in [Vector2(-125.0, -445.0), Vector2(585.0, 330.0)]:
		var spot: Variant = find_clear_spot(plan, target, 9.0, 90.0)
		if spot != null:
			_put(plan, rng, "water_tower", spot, rng.randf() * TAU, INF, true)


static func _park(plan: WorldPlan, rng: RandomNumberGenerator) -> void:
	# the playground
	var spot: Variant = find_clear_spot(plan, Vector2(165.0, 55.0), 15.0, 120.0)
	if spot != null:
		var c: Vector2 = spot
		_put(plan, rng, "swing_set", c + Vector2(-4.0, -3.0), 0.0)
		_put(plan, rng, "slide", c + Vector2(5.0, -2.0), 0.4)
		_put(plan, rng, "seesaw", c + Vector2(-3.0, 5.0), 0.0)
		_put(plan, rng, "picnic_table", c + Vector2(10.0, 8.0), 0.7)
		_put(plan, rng, "picnic_table", c + Vector2(-11.0, 7.0), -0.5)
		_put(plan, rng, "bench", c + Vector2(0.0, 11.0), PI)
		_put(plan, rng, "trash_can", c + Vector2(2.0, 11.5), 0.0)
		plan.add_site({"kind": "sand", "pos": c + Vector2(0.0, 0.0), "radius": 10.5})
	# furniture along the promenade
	for r: Dictionary in plan.net.roads:
		if r.name != "Promenade":
			continue
		var s := 20.0
		var k := 0
		while s < float(r.len) - 15.0:
			var sgn := 1.0 if k % 2 == 0 else -1.0
			var f := _road_frame(plan, r, s, sgn * 2.2)
			if _free(plan, f.p, 1.2):
				_put(plan, rng, "bench", f.p, _facing(-(f.left as Vector2) * sgn), float(f.y))
			var f2 := _road_frame(plan, r, s + 4.0, -sgn * 2.0)
			if k % 3 == 0 and _free(plan, f2.p, 1.0):
				_put(plan, rng, "trash_can", f2.p, 0.0, float(f2.y))
			var f3 := _road_frame(plan, r, s + 14.0, sgn * 2.4)
			if k % 2 == 1 and _free(plan, f3.p, 1.0):
				_put(plan, rng, "lamp", f3.p, _facing(-(f3.left as Vector2) * sgn), float(f3.y))
			s += rng.randf_range(26.0, 36.0)
			k += 1
