# Checks the generated world's plan (no rendering, no nodes): the same seed gives the same world, the roads form one connected network
# with sane grades and sit level with the ground, and every building stands inside the world, clear of roads and water and of every other
# building, on level ground, and is a building the catalogue knows.
# Run with  godot --headless -s res://tests/world_plan.gd   (CI also fails the build on any SCRIPT ERROR in the output)
extends SceneTree

var failures := 0


func _initialize() -> void:
	BuildingCatalog.load_all()
	var plan := WorldPlan.new().generate(1)
	var again := WorldPlan.new().generate(1)
	var other := WorldPlan.new().generate(2)
	_check_determinism(plan, again, other)
	_check_catalog(plan)
	_check_roads(plan)
	_check_lots(plan)
	_check_index(plan)
	print("world_plan: %d roads, %d nodes, %d lots (%d buildings), plan %d ms" % [plan.net.roads.size(), plan.net.nodes.size(), plan.lots.size(),
		plan.lots.filter(func(l): return l.building != "").size(), plan.stats.ms])
	if failures == 0:
		print("world_plan: all good")
	quit(1 if failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", what)


# ---- reproducibility --------------------------------------------------------------------------------------------------------------------

func _check_determinism(a: WorldPlan, b: WorldPlan, other: WorldPlan) -> void:
	check(a.lots.size() == b.lots.size(), "same seed gives the same number of lots (%d vs %d)" % [a.lots.size(), b.lots.size()])
	check(a.net.roads.size() == b.net.roads.size() and a.net.nodes.size() == b.net.nodes.size(), "same seed gives the same road network")
	var same := true
	for i in mini(a.lots.size(), b.lots.size()):
		var la: Dictionary = a.lots[i]
		var lb: Dictionary = b.lots[i]
		if la.building != lb.building or not (la.get("origin", Vector2.ZERO) as Vector2).is_equal_approx(lb.get("origin", Vector2.ZERO)):
			same = false
			break
	check(same, "same seed puts the same buildings in the same places")
	var differs := other.lots.size() != a.lots.size()
	for i in mini(a.lots.size(), other.lots.size()):
		if a.lots[i].building != other.lots[i].building:
			differs = true
			break
	check(differs, "a different seed gives a different town")
	for p in [Vector2(0, 0), Vector2(-250, 180), Vector2(333, -75), Vector2(-500, -500)]:
		check(is_equal_approx(a.terrain.height(p.x, p.y), b.terrain.height(p.x, p.y)), "the same seed gives the same ground at %s" % p)


# ---- the catalogue -------------------------------------------------------------------------------------------------------------------------

func _check_catalog(plan: WorldPlan) -> void:
	var used := {}
	for lot: Dictionary in plan.lots:
		if lot.building != "":
			used[lot.building] = true
	for key: String in used:
		var e := BuildingCatalog.get_entry(key)
		check(not e.is_empty(), "building '%s' is in the catalogue" % key)
		for field in ["file", "min_x", "max_x", "min_z", "max_z", "door_x", "walls", "roof", "lot_min"]:
			check(e.has(field), "catalogue entry '%s' has '%s'" % [key, field])
		if e.has("file"):
			check(ResourceLoader.exists(e.file), "the model for '%s' exists (%s)" % [key, e.get("file", "")])
	var types := {}
	for key: String in used:
		types[BuildingCatalog.get_entry(key).get("type", "?")] = true
	for want in ["house", "twostorey", "bungalow", "shop", "apartment", "warehouse", "school", "church", "barn", "cabin", "petrol", "strip"]:
		check(types.has(want), "the town has at least one '%s' building" % want)


# ---- roads -----------------------------------------------------------------------------------------------------------------------------------

func _check_roads(plan: WorldPlan) -> void:
	var net := plan.net
	var worst_grade := 0.0
	var worst_name := ""
	var off_ground := 0
	var checked := 0
	for r: Dictionary in net.roads:
		var pos: PackedVector2Array = r.sec_pos
		var h: PackedFloat32Array = r.sec_h
		check(pos.size() >= 2 and h.size() == pos.size(), "road %d (%s) has cross-sections" % [r.id, r.name])
		for k in range(1, pos.size()):
			var step := pos[k].distance_to(pos[k - 1])
			if step > 0.5:
				var grade := absf(h[k] - h[k - 1]) / step
				if grade > worst_grade:
					worst_grade = grade
					worst_name = "%s #%d at %s" % [r.name, r.id, pos[k]]
			check(is_finite(h[k]), "road %d has a finite height at section %d" % [r.id, k])
		# the ground is cut level with the road, a little under it (not over bridges)
		for k in range(0, pos.size(), 5):
			if plan.creek_distance(pos[k]) < float(plan.creek.half) + 5.0:
				continue
			checked += 1
			var want: float = h[k] - WorldPlan.BED
			if absf(plan.terrain.height(pos[k].x, pos[k].y) - want) > 0.15:
				off_ground += 1
	print("world_plan: steepest road grade %.1f%% (%s)" % [worst_grade * 100.0, worst_name])
	check(worst_grade < 0.18, "no road is steeper than 18%% (worst %.1f%%: %s)" % [worst_grade * 100.0, worst_name])
	check(off_ground <= checked / 50, "the ground follows the roads (%d of %d samples off by more than 15 cm)" % [off_ground, checked])
	# one connected network
	var seen := {0: true}
	var queue := [0]
	while not queue.is_empty():
		var n: Dictionary = net.nodes[queue.pop_back()]
		for e: Dictionary in n.edges:
			var r: Dictionary = net.roads[e.road]
			for other: int in [int(r.a), int(r.b)]:
				if not seen.has(other):
					seen[other] = true
					queue.append(other)
	check(seen.size() == net.nodes.size(), "every road junction can be reached from every other (%d of %d)" % [seen.size(), net.nodes.size()])
	# every junction has a polygon (or is a plain dead end that builds its own cap)
	for n: Dictionary in net.nodes:
		if n.edges.size() >= 3:
			check((n.poly as PackedVector2Array).size() >= 3, "junction %d has a polygon" % n.id)


# ---- lots and buildings --------------------------------------------------------------------------------------------------------------

static func _corners(c: Vector2, axis: Vector2, hw: float, hd: float) -> PackedVector2Array:
	var n := Geo.left_of(axis)
	return PackedVector2Array([c + axis * hw + n * hd, c + axis * hw - n * hd, c - axis * hw - n * hd, c - axis * hw + n * hd])


# Separating-axis test for two turned rectangles.
static func _overlap(c1: Vector2, a1: Vector2, hw1: float, hd1: float, c2: Vector2, a2: Vector2, hw2: float, hd2: float) -> bool:
	if c1.distance_to(c2) > hw1 + hd1 + hw2 + hd2:
		return false
	var p1 := _corners(c1, a1, hw1, hd1)
	var p2 := _corners(c2, a2, hw2, hd2)
	for axis: Vector2 in [a1, Geo.left_of(a1), a2, Geo.left_of(a2)]:
		var lo1 := 1e9
		var hi1 := -1e9
		var lo2 := 1e9
		var hi2 := -1e9
		for p in p1:
			lo1 = minf(lo1, p.dot(axis))
			hi1 = maxf(hi1, p.dot(axis))
		for p in p2:
			lo2 = minf(lo2, p.dot(axis))
			hi2 = maxf(hi2, p.dot(axis))
		if hi1 < lo2 or hi2 < lo1:
			return false
	return true


func _check_lots(plan: WorldPlan) -> void:
	var built: Array = plan.lots.filter(func(l): return l.building != "")
	check(built.size() >= 150, "at least 150 buildings (%d)" % built.size())
	var half := WorldPlan.HALF
	var bad_bounds := 0
	var bad_road := 0
	var bad_water := 0
	var bad_level := 0
	var overlaps := 0
	for i in built.size():
		var l: Dictionary = built[i]
		var fp: Dictionary = l.footprint
		var axis: Vector2 = l.xaxis
		var corners := _corners(fp.centre, axis, float(fp.hw) - 0.4, float(fp.hd) - 0.4)
		var worst_dh := 0.0
		for p in corners:
			if absf(p.x) > half - 2.0 or absf(p.y) > half - 2.0:
				bad_bounds += 1
			var hit := plan.net.nearest_road_point(p, 60.0)
			if not hit.is_empty() and float(hit.dist) < RoadProfiles.corridor_of(plan.net.roads[hit.road].kind) - 0.3:
				bad_road += 1
				printerr("  on road: lot %d (%s, zone %s) corner %s is %.1f m from %s #%d (corridor %.1f)" % [l.id, l.building, l.zone, p, hit.dist,
					plan.net.roads[hit.road].name, hit.road, RoadProfiles.corridor_of(plan.net.roads[hit.road].kind)])
			if plan.occ.has(p.x, p.y, OccGrid.WATER):
				bad_water += 1
			worst_dh = maxf(worst_dh, absf(plan.terrain.height(p.x, p.y) - float(l.h)))
		if worst_dh > 0.45:
			bad_level += 1
			printerr("  not level: lot %d (%s, zone %s) at %s differs by %.2f m from its pad" % [l.id, l.building, l.zone, fp.centre, worst_dh])
		for j in range(i + 1, built.size()):
			var m: Dictionary = built[j]
			var fq: Dictionary = m.footprint
			if _overlap(fp.centre, axis, float(fp.hw), float(fp.hd), fq.centre, m.xaxis, float(fq.hw), float(fq.hd)):
				overlaps += 1
				printerr("  overlap: lot %d (%s) and lot %d (%s)" % [l.id, l.building, m.id, m.building])
	check(bad_bounds == 0, "every building is inside the world (%d corners outside)" % bad_bounds)
	check(bad_road == 0, "no building stands on a road (%d corners on one)" % bad_road)
	check(bad_water == 0, "no building stands in water (%d corners)" % bad_water)
	check(bad_level == 0, "every building stands on level ground (%d do not)" % bad_level)
	check(overlaps == 0, "no two buildings overlap (%d pairs do)" % overlaps)


# ---- the chunk index ---------------------------------------------------------------------------------------------------------------------

func _check_index(plan: WorldPlan) -> void:
	var listed := {}
	for c: Vector2i in plan.chunk_items:
		for id: int in plan.chunk_items[c].lots:
			listed[id] = true
	for l: Dictionary in plan.lots:
		check(listed.has(l.id), "lot %d is listed in a chunk" % l.id)
	var road_chunks := 0
	for c: Vector2i in plan.chunk_items:
		if not (plan.chunk_items[c].road_ranges as Array).is_empty():
			road_chunks += 1
	check(road_chunks >= 60, "roads are indexed into the chunks they cross (%d chunks)" % road_chunks)
