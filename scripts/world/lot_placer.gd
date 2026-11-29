# Puts buildings along a road, one lot at a time, the way a street gets built: walk along the road's edge, pick a building, give it a lot
# as wide as it needs, set it back from the footpath, make sure it fits (clear of roads, other buildings and yards, not on a steep slope),
# claim the ground, and move on. Lots follow curved roads (they fan out round bends) and shrink to fit whatever space is left.
#
# A lot is plain data: {id, building (catalog key or ""), origin, yaw, h, quad, depth, frontage, drive, path, fence, bin, style, overgrowth, ...}
class_name LotPlacer
extends RefCounted


# Walk along one side of a road (side = +1 for the left of its direction of travel, -1 for the right) placing buildings.
#   prm.types      Array of [catalog key, weight]
#   prm.lot_w      Vector2(min, max) lot frontage in metres
#   prm.setback    Vector2(min, max) from the corridor edge to the front wall (porches stand in front of it)
#   prm.max_depth  how deep the yard may run
#   prm.gap        chance (0..1) that a lot is left empty (a vacant plot)
#   prm.wild       Vector3 of weights for overgrowth level 0 / 1 / 2
#   prm.walls      Array of [wall kind, weight]
#   prm.fence      true to fence the sides and back
#   prm.district   district id
static func place_row(plan: WorldPlan, rid: int, side: int, prm: Dictionary) -> int:
	var road: Dictionary = plan.net.roads[rid]
	var corridor := RoadProfiles.corridor_of(road.kind)
	var s: float = float(road.trim[0]) + float(prm.get("end_margin", 3.0))
	var s_end: float = float(road.len) - float(road.trim[1]) - float(prm.get("end_margin", 3.0))
	var rng := plan.rng
	var placed := 0
	var guard := 0
	while s < s_end - 6.0 and guard < 400:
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
		var lot := _try_lot(plan, road, side, corridor, s0, s1, key, entry, prm)
		if lot.is_empty():
			s += 5.0
			continue
		plan.add_lot(lot)
		placed += 1
		s = s1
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


static func _try_lot(plan: WorldPlan, road: Dictionary, side: int, corridor: float, s0: float, s1: float, key: String, entry: Dictionary, prm: Dictionary) -> Dictionary:
	var rng := plan.rng
	var occ := plan.occ
	var sc := (s0 + s1) * 0.5
	var pts: PackedVector2Array = road.pts
	var cum: PackedFloat32Array = road.cum
	var tangent := Geo.tangent_at(pts, cum, sc, 4.0)
	var out := Geo.left_of(tangent) * float(side)
	var p0 := Geo.point_at(pts, cum, s0)
	var p1 := Geo.point_at(pts, cum, s1)
	var out0 := Geo.left_of(Geo.tangent_at(pts, cum, s0, 3.0)) * float(side)
	var out1 := Geo.left_of(Geo.tangent_at(pts, cum, s1, 3.0)) * float(side)
	var pc := Geo.point_at(pts, cum, sc)
	var front_pt := pc + out * corridor
	# how far the yard can run before it meets a road, another yard, a building or water
	var max_depth: float = prm.get("max_depth", 34.0)
	# (the probe starts a little way in, because the grid's 2 m cells make the first one beside the corridor unreliable)
	var run := occ.free_run(front_pt + out * 2.5, out, max_depth + 3.0, OccGrid.ROAD | OccGrid.LOT | OccGrid.BUILDING | OccGrid.WATER | OccGrid.CLEAR)
	var depth := minf(max_depth, run + 2.5 - 1.2)
	var lot := {"road": road.id, "side": side, "s0": s0, "s1": s1, "frontage": s1 - s0, "building": "", "district": prm.get("district", 0)}
	var face := -out
	var xaxis := Vector2(face.y, -face.x)
	var h := plan.net.height_at(road.id, sc)
	if key == "" or rng.randf() < float(prm.get("gap", 0.0)):
		if depth < 10.0:
			return {}
		lot["depth"] = depth
		return _finish_lot(plan, lot, p0, p1, out0, out1, corridor, depth, h, prm)
	var setback := rng.randf_range((prm.setback as Vector2).x, (prm.setback as Vector2).y)
	var min_x: float = entry.min_x
	var max_x: float = entry.max_x
	var min_z: float = entry.min_z
	var max_z: float = entry.max_z
	var need_depth := setback + (max_z - min_z) - maxf(max_z, 0.0) + 5.0
	if depth < need_depth:
		plan.count("no_depth")
		return {}
	var dxo := -(min_x + max_x) * 0.5 + rng.randf_range(-0.8, 0.8)      # slides the building along the front so it sits in the middle of its lot
	var origin := front_pt + out * setback + xaxis * dxo
	var centre := origin + xaxis * ((min_x + max_x) * 0.5) + face * ((min_z + max_z) * 0.5)
	var hw := (max_x - min_x) * 0.5 + 1.2
	var hd := (max_z - min_z) * 0.5 + 1.2
	if occ.rect_hits(centre, xaxis, hw, hd, OccGrid.ROAD | OccGrid.BUILDING | OccGrid.WATER | OccGrid.LOT | OccGrid.CLEAR):
		plan.count("footprint_blocked")
		return {}
	var tallest_slope := plan.terrain.slope(origin.x, origin.y, 3.0)
	if tallest_slope > float(prm.get("max_slope", 0.14)):
		plan.count("too_steep")
		return {}
	lot["building"] = key
	lot["origin"] = origin
	lot["yaw"] = atan2(face.x, face.y)
	lot["xaxis"] = xaxis
	lot["face"] = face
	lot["setback"] = setback
	lot["depth"] = depth
	lot["footprint"] = {"centre": centre, "hw": hw - 1.2, "hd": hd - 1.2}
	# a driveway to the garage, or down the side of the house
	var garage: Variant = entry.get("garage")
	var drive := {}
	if garage != null:
		var gx: float = (garage as Dictionary).door_x
		drive = {"x": gx, "width": 5.6, "length": setback + float((garage as Dictionary).front_y)}
	elif prm.get("side_drive", true):
		var dir_x := 1.0 if rng.randf() < 0.5 else -1.0
		drive = {"x": (max_x + 2.2) if dir_x > 0.0 else (min_x - 2.2), "width": 3.0, "length": setback + 6.0}
	lot["drive"] = drive
	lot["door_x"] = float(entry.get("door_x", 0.0))
	lot["path_len"] = setback - maxf(max_z, 0.0)
	var bin_side := 1.0 if rng.randf() < 0.5 else -1.0
	if not drive.is_empty():
		lot["bin"] = front_pt + out * 0.8 + xaxis * (dxo + float(drive.x) + bin_side * (float(drive.width) * 0.5 + 0.7))
	return _finish_lot(plan, lot, p0, p1, out0, out1, corridor, depth, h, prm)


static func _finish_lot(plan: WorldPlan, lot: Dictionary, p0: Vector2, p1: Vector2, out0: Vector2, out1: Vector2, corridor: float, depth: float, h: float, prm: Dictionary) -> Dictionary:
	var rng := plan.rng
	var a := p0 + out0 * corridor
	var b := p1 + out1 * corridor
	var c := b + out1 * depth
	var d := a + out0 * depth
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
		plan.occ.stamp_rect(fp.centre, lot.xaxis, fp.hw + 1.2, fp.hd + 1.2, OccGrid.BUILDING)
	plan.terrain.add_pad(centre, axis, maxf((b - a).length() * 0.5 - 0.4, 1.0), maxf(depth * 0.5 - 0.4, 1.0), h, 4.5)
	# how overgrown it is, and how it is dressed
	var w: Vector3 = prm.get("wild", Vector3(0.35, 0.45, 0.2))
	var roll := rng.randf() * (w.x + w.y + w.z)
	lot["overgrowth"] = 0 if roll < w.x else (1 if roll < w.x + w.y else 2)
	if lot.building != "":
		var kind := "siding"
		var walls: Array = prm.get("walls", [["siding", 0.6], ["stucco", 0.2], ["brick", 0.2]])
		kind = _pick(rng, walls)
		var tint := Color.WHITE
		if kind == "siding":
			tint = Styles.pick(rng, Styles.SIDING)
		elif kind == "stucco":
			tint = Styles.pick(rng, Styles.STUCCO)
		lot["style"] = Styles.house(rng, kind, tint)
		# fence along the low-x side and across the back
		if prm.get("fence", true):
			var fence := []
			var axis_lot: Vector2 = lot.xaxis
			var low_is_start := axis_lot.dot(b - a) > 0.0
			var front_ref: float = float(lot.setback) if lot.has("setback") else 8.0
			var base_a := a if low_is_start else b
			var out_a := out0 if low_is_start else out1
			fence.append([base_a + out_a * front_ref, base_a + out_a * depth])
			fence.append([d, c])
			lot["fence"] = fence
	return lot
