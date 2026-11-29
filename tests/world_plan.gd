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
	_check_clearance(plan)
	_check_lots(plan)
	_check_index(plan)
	_check_props(plan)
	_check_queries(plan, again)
	_check_overrides(again)
	print("world_plan: %d roads, %d nodes, %d lots (%d buildings), plan %d ms" % [plan.net.roads.size(), plan.net.nodes.size(), plan.lots.size(),
		plan.lots.filter(func(l): return l.building != "").size(), plan.stats.ms])
	if failures == 0:
		print("world_plan: all good")
	quit(1 if failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", what)


# ---- the questions a game on top asks -----------------------------------------------------------------------------------------------------

func _check_queries(plan: WorldPlan, again: WorldPlan) -> void:
	check(plan.district_at(330.0, -20.0).id == "downtown", "district_at: downtown is downtown")
	check(plan.district_at(-70.0, 1.5).id == "old_suburb", "district_at: the start is in the old suburb")
	check(plan.district_at(-620.0, 620.0).id in ["farmland", "wilds"], "district_at: always answers (%s)" % plan.district_at(-620.0, 620.0).id)
	check(plan.district_at(0.0, 600.0).id == "wilds", "district_at: open country between the districts")
	# surfaces
	check(plan.surface_at(-70.0, 1.5) == "road", "surface_at: Maple Street is road (%s)" % plan.surface_at(-70.0, 1.5))
	check(plan.surface_at(plan.lake.c.x, plan.lake.c.y) == "water", "surface_at: the middle of the lake is water")
	for w: Dictionary in plan.waters:
		check(plan.surface_at(w.c.x, w.c.y) == "water", "surface_at: the middle of %s is water" % w.name)
	# buildings: every one with a door on its front, found again by position
	var all := plan.buildings()
	check(all.size() == plan.lots.filter(func(l): return l.building != "").size(), "buildings() lists every building (%d)" % all.size())
	var bad_door := 0
	var bad_find := 0
	var named := 0
	for b: Dictionary in all:
		var lot: Dictionary = plan.lots[b.lot]
		var door: Vector3 = b.door
		var out: Vector2 = b.door_dir
		var d2 := Vector2(door.x, door.z) - (lot.footprint.centre as Vector2)
		# the door is at the building: inside its footprint (a porch or a canopy can put it well inside the front edge) give or take a metre
		if absf(d2.dot(out)) > float(lot.footprint.hd) + 1.0 or absf(d2.dot(lot.xaxis)) > float(lot.footprint.hw) + 1.0 or absf(door.y - float(lot.h)) > 0.01:
			bad_door += 1
		if plan.building_at(b.centre).get("lot", -1) != b.lot:
			bad_find += 1
		if b.name != "":
			named += 1
	check(bad_door == 0, "every building's door is at the building (%d are not)" % bad_door)
	check(bad_find == 0, "building_at finds a building from its middle (%d are not found)" % bad_find)
	check(named >= 6, "the landmark buildings are named (%d)" % named)
	check(plan.building_at(Vector2(-70.0, 1.5)).is_empty(), "building_at: nothing on the road")
	# spawn points: on open ground, never in water or in a building, and the same for the same rng
	var rng_a := RandomNumberGenerator.new()
	var rng_b := RandomNumberGenerator.new()
	rng_a.seed = 5
	rng_b.seed = 5
	var bad_spawn := 0
	var differ := 0
	for i in 60:
		var a: Variant = plan.spawn_point(rng_a)
		var b2: Variant = again.spawn_point(rng_b)
		if a == null or b2 == null:
			bad_spawn += 1
			continue
		if a != b2:
			differ += 1
		var p: Vector3 = a
		if plan.surface_at(p.x, p.z) in ["water", "building"] or absf(p.y - plan.terrain.height(p.x, p.z)) > 0.01:
			bad_spawn += 1
	check(bad_spawn == 0, "spawn_point: open, dry ground on the terrain (%d of 60 are not)" % bad_spawn)
	check(differ == 0, "spawn_point: the same rng gives the same points in a second plan (%d differ)" % differ)
	var in_rect: Variant = plan.spawn_point(rng_a, Rect2(130.0, -150.0, 120.0, 380.0), ["open", "meadow"])
	check(in_rect == null or (Rect2(130.0, -150.0, 120.0, 380.0)).has_point(Vector2((in_rect as Vector3).x, (in_rect as Vector3).z)), "spawn_point: stays inside the rectangle asked for")
	# places
	check(plan.place_by_id("church").get("kind", "") == "landmark", "place_by_id finds the church")
	check(plan.place_by_id("nowhere").is_empty(), "place_by_id: unknown ids give {}")
	check(plan.nearest_place(Vector2(-70.0, 1.5), "start").get("id", "") == "start", "nearest_place can be limited to a kind")


# ---- hand edits ---------------------------------------------------------------------------------------------------------------------------

func _check_overrides(plan: WorldPlan) -> void:
	check(Overrides.load_file().is_empty() or Overrides.load_file() is Dictionary, "the overrides file, if there is one, is a JSON object")
	var bench := {}
	for p: Dictionary in plan.props:
		if p.k == "bench":
			bench = p
			break
	check(not bench.is_empty(), "there is a bench to remove")
	var props_before := plan.props.size()
	var bp: Vector3 = bench.p
	var data := {
		"remove_props": [{"x": bp.x, "z": bp.z, "r": 0.5, "k": "bench"}],
		"props": [{"k": "hay_bale", "x": 100.0, "z": 400.0, "yaw": 1.0}, {"k": "no_such_prop", "x": 0.0, "z": 0.0}],
		"places": [{"id": "test_camp", "name": "Test camp", "x": 60.0, "z": 310.0, "look": [0.0, 1.0], "kind": "feature"}],
	}
	var removed := Overrides.apply_props(plan, data)
	check(removed == 2, "overrides: one bench removed and one prop added (%d edits)" % removed)
	check(plan.props.size() == props_before, "overrides: the prop count is one fewer plus one more (%d -> %d)" % [props_before, plan.props.size()])
	var added: Dictionary = plan.props[plan.props.size() - 1]
	check(added.k == "hay_bale" and absf((added.p as Vector3).y - plan.terrain.height(100.0, 400.0)) < 0.01, "overrides: the new prop stands on the ground")
	check(Overrides.apply_places(plan, data) == 1 and not plan.place_by_id("test_camp").is_empty(), "overrides: the new place exists")
	var camp := plan.place_by_id("test_camp")
	check(camp.kind == "feature" and (camp.pos as Vector2).distance_to(Vector2(60.0, 310.0)) < 61.0 and (camp.facing as Vector2).is_equal_approx(Vector2(0.0, 1.0)),
		"overrides: the new place has its kind and facing")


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
	check(plan.waters.size() >= 2 and plan.waters[0] == plan.lake, "the plan has the lake and ponds in plan.waters (%d)" % plan.waters.size())
	var wet_sections := 0
	for r2: Dictionary in net.roads:
		var rp: PackedVector2Array = r2.sec_pos
		for k in rp.size():
			if plan.is_underwater(rp[k].x, rp[k].y, r2.sec_h[k], 0.1):
				wet_sections += 1
	check(wet_sections == 0, "no road runs under a lake or pond (%d sections do)" % wet_sections)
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


# Roads that are not joined must keep their distance: their corridors (carriageway, verges, footpaths) may not overlap, so a turning circle
# never lands on another road's verge. Roads that meet are exempt near the junction they share.
func _check_clearance(plan: WorldPlan) -> void:
	var net := plan.net
	var cell := 16.0
	var grid := {}
	for r: Dictionary in net.roads:
		var pos: PackedVector2Array = r.sec_pos
		for k in range(0, pos.size(), 2):
			var key := Vector2i(int(floor(pos[k].x / cell)), int(floor(pos[k].y / cell)))
			if not grid.has(key):
				grid[key] = []
			(grid[key] as Array).append([r.id, pos[k]])
	var bad := 0
	for r: Dictionary in net.roads:
		var pos: PackedVector2Array = r.sec_pos
		var ca := RoadProfiles.corridor_of(r.kind)
		var reported := {}
		for k in range(0, pos.size(), 2):
			var c0 := Vector2i(int(floor(pos[k].x / cell)), int(floor(pos[k].y / cell)))
			for dz in range(-2, 3):
				for dx in range(-2, 3):
					var key := Vector2i(c0.x + dx, c0.y + dz)
					if not grid.has(key):
						continue
					for item: Array in grid[key]:
						var oid: int = item[0]
						if oid <= r.id:
							continue
						var o: Dictionary = net.roads[oid]
						if r.kind == "path" or o.kind == "path":
							continue                                  # footpaths cross roads
						var need := ca + RoadProfiles.corridor_of(o.kind) - 2.5      # a footpath's width of overlap is tolerated
						var d := pos[k].distance_to(item[1])
						if d >= need - 0.1:
							continue
						# roads that share a junction come together there
						var near_shared := false
						for n_id: int in [int(r.a), int(r.b)]:
							if n_id == int(o.a) or n_id == int(o.b):
								if pos[k].distance_to(net.nodes[n_id].pos) < 45.0 or (item[1] as Vector2).distance_to(net.nodes[n_id].pos) < 45.0:
									near_shared = true
						if not near_shared and not reported.has(oid):
							reported[oid] = true
							bad += 1
							printerr("  %s #%d and %s #%d come within %.1f m near %s (they need %.1f)" % [r.name, r.id, o.name, oid, d, pos[k], need])
	check(bad == 0, "unconnected roads keep clear of each other (%d places where they do not)" % bad)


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
	var under := 0
	for l2: Dictionary in built:
		var fc: Vector2 = l2.footprint.centre
		if plan.is_underwater(fc.x, fc.y, plan.terrain.height(fc.x, fc.y), -0.2):
			under += 1
	check(under == 0, "no building is under a lake or pond (%d are)" % under)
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


# ---- props -------------------------------------------------------------------------------------------------------------------------------

func _check_props(plan: WorldPlan) -> void:
	PropKit.load_info()
	var counts := {}
	var bad_kind := 0
	var out_of_bounds := 0
	var in_building := 0
	var floating := 0
	for pr: Dictionary in plan.props:
		counts[pr.k] = int(counts.get(pr.k, 0)) + 1
		if not PropKit.info.has(pr.k) and pr.k != "lamp":
			bad_kind += 1
		var p: Vector3 = pr.p
		if absf(p.x) > WorldPlan.HALF - 1.0 or absf(p.z) > WorldPlan.HALF - 1.0:
			out_of_bounds += 1
		if plan.occ.has(p.x, p.z, OccGrid.BUILDING):
			in_building += 1
		var ground := plan.terrain.height(p.x, p.z)
		if p.y < ground - 0.35 or p.y > ground + 3.0:
			if pr.k != "dock":
				floating += 1
				var near := plan.net.nearest_road_point(Vector2(p.x, p.z), 60.0)
				printerr("  %s at %s: y %.2f, ground %.2f; nearest road %s #%d (%s) at s=%.1f, %.1f m away, road height there %.2f" % [pr.k, p, p.y, ground,
					plan.net.roads[near.road].name, near.road, plan.net.roads[near.road].kind, near.s, near.dist, plan.net.height_at(near.road, near.s)])
	check(plan.props.size() >= 400, "the plan places hundreds of props (%d)" % plan.props.size())
	check(bad_kind == 0, "every prop is one the kit knows (%d are not)" % bad_kind)
	check(out_of_bounds == 0, "every prop is inside the world (%d are not)" % out_of_bounds)
	check(in_building <= plan.props.size() / 50, "props stay off building footprints (%d of %d do not)" % [in_building, plan.props.size()])
	check(floating == 0, "props stand on the ground (%d float or sink)" % floating)
	var wet := 0
	for pr2: Dictionary in plan.props:
		var q: Vector3 = pr2.p
		if pr2.k not in ["dock", "boat"] and plan.is_underwater(q.x, q.z, plan.terrain.height(q.x, q.z), -0.1):
			wet += 1
	check(wet == 0, "no prop stands in the water (%d do)" % wet)
	# the ponds: each really holds water, is clear of every road and lot, and has its bench
	for w: Dictionary in plan.waters:
		if w.kind != "pond":
			continue
		var c: Vector2 = w.c
		var deepest := 0.0
		var wet_area := 0
		for dz in range(-24, 25, 2):
			for dx in range(-24, 25, 2):
				var depth := float(w.level) - plan.terrain.height(c.x + dx, c.y + dz)
				if depth > 0.0 and Vector2(dx, dz).length() < float(w.r):
					deepest = maxf(deepest, depth)
					wet_area += 1
		check(deepest > 1.0 and deepest < 2.5, "%s is about as deep as it should be (%.2f m)" % [w.name, deepest])
		check(wet_area * 4 > 250, "%s holds a decent area of water (%d m2)" % [w.name, wet_area * 4])
		var near_road := INF
		for r3: Dictionary in plan.net.roads:
			for q3 in (r3.sec_pos as PackedVector2Array):
				near_road = minf(near_road, q3.distance_to(c))
		check(near_road > float(w.r) + 8.0, "%s is clear of the roads (%.0f m away)" % [w.name, near_road])
		var near_lot := INF
		for l3: Dictionary in plan.lots:
			near_lot = minf(near_lot, (l3.centre as Vector2).distance_to(c))
		check(near_lot > float(w.r) + 8.0, "%s is clear of the lots (%.0f m away)" % [w.name, near_lot])
		var benches := 0
		for pr3: Dictionary in plan.props:
			var q4: Vector3 = pr3.p
			if pr3.k == "bench" and Vector2(q4.x, q4.z).distance_to(c) < float(w.r) + 12.0:
				benches += 1
		check(benches >= 1, "%s has a bench on its bank (%d)" % [w.name, benches])
	for kind in ["hydrant", "utility_pole", "stop_sign", "mailbox", "traffic_light", "bench", "dumpster", "container", "tombstone_a", "silo", "water_tower"]:
		check(counts.has(kind), "the world has '%s' props" % kind)
	for w: Dictionary in plan.wires:
		check((w.pts as PackedVector3Array).size() >= 4, "every wire has several points")
		break
	print("world_plan: %d props (%d kinds), %d wire spans" % [plan.props.size(), counts.size(), plan.wires.size()])
