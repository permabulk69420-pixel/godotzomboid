# Puts buildings along a road (or around a cul-de-sac), one lot at a time, the way a street gets built: walk along the edge, pick a
# building, give it a lot as wide as it needs, set it back from the footpath, make sure it fits (clear of roads, other buildings and
# yards, not on a steep slope), claim the ground, and move on. Lots follow curved roads (they fan out round bends) and shrink to fit.
#
# A lot is plain data: {id, building (catalog key or ""), origin, yaw, h, quad, depth, frontage, drive, path, fence, bin, style, ...}
#
# Parameters (prm): types [[key, weight]], lot_w Vector2, setback Vector2, max_depth, gap (chance of an empty plot), wild Vector3 (weights of
# overgrowth 0/1/2), walls [[texture kind, weight]] (default: the building's own list), fence, side_drive, urban (flush to the footpath, no
# yard), margin (extra clearance round a building's footprint), district.
class_name LotPlacer
extends RefCounted

const BLOCKERS := OccGrid.ROAD | OccGrid.BUILDING | OccGrid.WATER | OccGrid.LOT | OccGrid.CLEAR


# Walk along one side of a road (side = +1 for the left of its direction of travel, -1 for the right) placing buildings.
static func place_row(plan: WorldPlan, rid: int, side: int, prm: Dictionary) -> int:
	var road: Dictionary = plan.net.roads[rid]
	var corridor := RoadProfiles.corridor_of(road.kind)
	var end_margin: float = prm.get("end_margin", 3.0)
	var s: float = float(road.trim[0]) + end_margin
	var s_end: float = float(road.len) - float(road.trim[1]) - end_margin
	var rng := plan.rng
	var pts: PackedVector2Array = road.pts
	var cum: PackedFloat32Array = road.cum
	var placed := 0
	var guard := 0
	while s < s_end - 5.0 and guard < 600:
		guard += 1
		var key := _pick(rng, prm.types)
		var entry := BuildingCatalog.get_entry(key) if key != "" else {}
		var lot_min: float = float(entry.get("lot_min", 12.0))
		var lot_w := maxf(rng.randf_range((prm.lot_w as Vector2).x, (prm.lot_w as Vector2).y), lot_min)
		if s + lot_w > s_end:
			lot_w = s_end - s
			if lot_w < lot_min:
				break
		var s0 := s
		var s1 := s + lot_w
		var sc := (s0 + s1) * 0.5
		var tangent := Geo.tangent_at(pts, cum, sc, 4.0)
		var out := Geo.left_of(tangent) * float(side)
		var out0 := Geo.left_of(Geo.tangent_at(pts, cum, s0, 3.0)) * float(side)
		var out1 := Geo.left_of(Geo.tangent_at(pts, cum, s1, 3.0)) * float(side)
		var ctx := {"road": rid, "side": side, "s0": s0, "s1": s1, "out": out, "out0": out0, "out1": out1,
			"a": Geo.point_at(pts, cum, s0) + out0 * corridor, "b": Geo.point_at(pts, cum, s1) + out1 * corridor,
			"front": Geo.point_at(pts, cum, sc) + out * corridor, "h": plan.net.height_at(rid, sc)}
		var lot := _try_lot(plan, ctx, key, entry, prm)
		if lot.is_empty():
			s += 5.0
			continue
		plan.add_lot(lot)
		placed += 1
		s = s1
	return placed


# Lots round the far side of a cul-de-sac's turning circle. `nid` is the dead-end node (its style is "bulb").
static func place_around(plan: WorldPlan, nid: int, prm: Dictionary) -> int:
	var node: Dictionary = plan.net.nodes[nid]
	var edge: Dictionary = node.edges[0]
	var road: Dictionary = plan.net.roads[edge.road]
	var kind: String = road.kind
	var corridor_out := RoadProfiles.corridor_of(kind) - RoadProfiles.half_of(kind)
	var bulb_r: float = road.opts.get("bulb_radius", 11.5)
	var radius := bulb_r + corridor_out
	var c: Vector2 = node.pos
	var into := plan.net._edge_dir(road, edge.end)             # from the circle's centre along the road
	var ang0 := into.angle() + 1.15                           # leave the road's own mouth to the lots beside it
	var ang1 := into.angle() + TAU - 1.15
	var rng := plan.rng
	var placed := 0
	var ang := ang0
	var guard := 0
	while ang < ang1 - 0.2 and guard < 60:
		guard += 1
		var key := _pick(rng, prm.types)
		var entry := BuildingCatalog.get_entry(key) if key != "" else {}
		var w := maxf(rng.randf_range((prm.lot_w as Vector2).x, (prm.lot_w as Vector2).y), float(entry.get("lot_min", 12.0)))
		var dang := w / radius
		if ang + dang > ang1:
			break
		var a_dir := Vector2.from_angle(ang)
		var b_dir := Vector2.from_angle(ang + dang)
		var mid_dir := Vector2.from_angle(ang + dang * 0.5)
		var ctx := {"road": road.id, "side": 1, "s0": 0.0, "s1": 0.0, "out": mid_dir, "out0": a_dir, "out1": b_dir,
			"a": c + a_dir * radius, "b": c + b_dir * radius, "front": c + mid_dir * radius, "h": float(node.h)}
		var lot := _try_lot(plan, ctx, key, entry, prm)
		if lot.is_empty():
			ang += 0.08
			continue
		plan.add_lot(lot)
		placed += 1
		ang += dang
	return placed


static func _pick(rng: RandomNumberGenerator, weighted: Array) -> String:
	var total := 0.0
	for e: Array in weighted:
		total += float(e[1])
	var r := rng.randf() * total
	for e: Array in weighted:
		r -= float(e[1])
		if r <= 0.0:
			return e[0]
	return (weighted[weighted.size() - 1] as Array)[0]


static func _try_lot(plan: WorldPlan, ctx: Dictionary, key: String, entry: Dictionary, prm: Dictionary) -> Dictionary:
	var rng := plan.rng
	var occ := plan.occ
	var out: Vector2 = ctx.out
	var front_pt: Vector2 = ctx.front
	var h: float = ctx.h
	var margin: float = prm.get("margin", 1.2)
	var urban: bool = prm.get("urban", false)
	# how far the yard can run before it meets a road, another yard, a building or water
	# (the probe starts a little way in, because the grid's 2 m cells make the first one beside the corridor unreliable)
	var max_depth: float = prm.get("max_depth", 34.0)
	var run := occ.free_run(front_pt + out * 2.5, out, max_depth + 3.0, BLOCKERS)
	var depth := minf(max_depth, run + 2.5 - 1.2)
	var lot := {"road": ctx.road, "side": ctx.side, "s0": ctx.s0, "s1": ctx.s1, "frontage": (ctx.b as Vector2).distance_to(ctx.a), "building": "",
		"district": prm.get("district", 0), "urban": urban, "zone": prm.get("zone", "")}
	var face := -out
	var xaxis := Vector2(face.y, -face.x)
	if key == "" or rng.randf() < float(prm.get("gap", 0.0)):
		if depth < 10.0:
			return {}
		lot["depth"] = depth
		return _finish_lot(plan, lot, ctx, depth, h, prm)
	var setback := rng.randf_range((prm.setback as Vector2).x, (prm.setback as Vector2).y)
	var min_x: float = entry.min_x
	var max_x: float = entry.max_x
	var min_z: float = entry.min_z
	var max_z: float = entry.max_z
	var need_depth := setback + (max_z - min_z) - maxf(max_z, 0.0) + (1.0 if urban else 5.0)
	if depth < need_depth:
		plan.count("no_depth")
		return {}
	var jitter: float = 0.0 if urban else rng.randf_range(-0.8, 0.8)
	var dxo := -(min_x + max_x) * 0.5 + jitter                 # slides the building along the front so it sits in the middle of its lot
	var origin := front_pt + out * setback + xaxis * dxo
	var centre := origin + xaxis * ((min_x + max_x) * 0.5) + face * ((min_z + max_z) * 0.5)
	var hw := (max_x - min_x) * 0.5 + margin
	var hd := (max_z - min_z) * 0.5 + margin
	if occ.rect_hits(centre, xaxis, hw, hd, BLOCKERS):
		plan.count("footprint_blocked")
		return {}
	if plan.terrain.slope(origin.x, origin.y, 3.0) > float(prm.get("max_slope", 0.14)):
		plan.count("too_steep")
		return {}
	lot["building"] = key
	lot["origin"] = origin
	lot["yaw"] = atan2(face.x, face.y)
	lot["xaxis"] = xaxis
	lot["face"] = face
	lot["setback"] = setback
	lot["depth"] = depth
	lot["margin"] = margin
	lot["footprint"] = {"centre": centre, "hw": hw - margin, "hd": hd - margin}
	# a driveway to the garage, or down the side of the house
	var garage: Variant = entry.get("garage")
	var drive := {}
	if garage != null:
		var gx: float = (garage as Dictionary).door_x
		drive = {"x": gx, "width": 5.6, "length": setback + float((garage as Dictionary).front_y)}
	elif prm.get("side_drive", true) and not urban:
		var dir_x := 1.0 if rng.randf() < 0.5 else -1.0
		drive = {"x": (max_x + 2.2) if dir_x > 0.0 else (min_x - 2.2), "width": 3.0, "length": setback + 6.0}
	lot["drive"] = drive
	lot["door_x"] = float(entry.get("door_x", 0.0))
	lot["path_len"] = setback - maxf(max_z, 0.0)
	var bin_side := 1.0 if rng.randf() < 0.5 else -1.0
	if not drive.is_empty():
		lot["bin"] = front_pt + out * 0.8 + xaxis * (dxo + float(drive.x) + bin_side * (float(drive.width) * 0.5 + 0.7))
	return _finish_lot(plan, lot, ctx, depth, h, prm)


static func _finish_lot(plan: WorldPlan, lot: Dictionary, ctx: Dictionary, depth: float, h: float, prm: Dictionary) -> Dictionary:
	var rng := plan.rng
	var a: Vector2 = ctx.a
	var b: Vector2 = ctx.b
	var c := b + (ctx.out1 as Vector2) * depth
	var d := a + (ctx.out0 as Vector2) * depth
	lot["quad"] = PackedVector2Array([a, b, c, d])
	lot["h"] = h
	var centre := (a + b + c + d) * 0.25
	var axis := (b - a).normalized()
	lot["centre"] = centre
	lot["axis"] = axis
	lot["hw"] = (b - a).length() * 0.5
	lot["hd"] = depth * 0.5
	# the ground it claims
	plan.occ.stamp_polygon(lot.quad, OccGrid.LOT)
	if lot.building != "":
		var fp: Dictionary = lot.footprint
		plan.occ.stamp_rect(fp.centre, lot.xaxis, fp.hw + float(lot.margin), fp.hd + float(lot.margin), OccGrid.BUILDING)
	plan.terrain.add_pad(centre, axis, maxf((b - a).length() * 0.5 - 0.4, 1.0), maxf(depth * 0.5 - 0.4, 1.0), h, 4.5)
	# how overgrown it is, and how it is dressed
	var w: Vector3 = prm.get("wild", Vector3(0.35, 0.45, 0.2))
	var roll := rng.randf() * (w.x + w.y + w.z)
	lot["overgrowth"] = 0 if roll < w.x else (1 if roll < w.x + w.y else 2)
	if lot.building != "":
		var entry := BuildingCatalog.get_entry(lot.building)
		var walls: Array = prm.get("walls", [])
		if walls.is_empty():
			for kind: String in entry.get("walls", ["siding"]):
				walls.append([kind, 1.0])
		var kind := _pick(rng, walls)
		lot["style"] = Styles.house(rng, kind, Styles.tint_for(rng, kind), String(entry.get("roof", "shingles")))
		# fence along the low-x side and across the back
		if prm.get("fence", true) and not prm.get("urban", false):
			var fence := []
			var axis_lot: Vector2 = lot.xaxis
			var low_is_start := axis_lot.dot(b - a) > 0.0
			var front_ref: float = float(lot.setback) if lot.has("setback") else 8.0
			var base_a := a if low_is_start else b
			var out_a: Vector2 = ctx.out0 if low_is_start else ctx.out1
			fence.append([base_a + out_a * front_ref, base_a + out_a * depth])
			fence.append([d, c])
			lot["fence"] = fence
	return lot
