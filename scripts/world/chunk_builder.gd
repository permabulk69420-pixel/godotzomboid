# Turns the plan into the contents of one 64 m chunk, as plain data: merged geometry per material, MultiMesh buffers, collision shapes and
# the list of nodes the main thread has to make. It reads the plan and kits and touches no node and no rendering-server resource, so any
# number of chunks can be built at once on worker threads.
#
# A chunk comes in two parts, because most of the world is far away most of the time:
#   FAR   (built for every chunk in range, cheap): the land and roads as ONE plain-coloured mesh, every building as its low-poly hull in
#         ONE mesh, every tree as a 30-triangle stand-in in ONE MultiMesh. Three draw calls for the whole chunk.
#   NEAR  (built on demand for the chunks around the player): textured ground, full buildings with their rooms, fences, lamps, bins, real
#         trees, grass, ivy, and everything the player can bump into or stand on.
class_name ChunkBuilder
extends RefCounted

const PART_FAR := 0
const PART_NEAR := 1
const CS := WorldPlan.CHUNK
const CELLS := 32                         # terrain cells per chunk side when near (2 m)
const FAR_CELLS := 16                     # and when far (4 m)
const NO_SHADOW_KEYS := ["glass", "ivy"]

static var keep_batches := false         # tests can ask for the raw batches to be left in the result

var plan: WorldPlan
var _shapes: Dictionary = {}              # reused simple collision shapes, by size
var _far_lin: Dictionary = {}             # material kind -> average colour (linear), for the far-away ground
var _wild_noise := FastNoiseLite.new()    # clumps and clearings in the woods
var _stand_noise := FastNoiseLite.new()   # which species grow where


func _init(world_plan: WorldPlan) -> void:
	plan = world_plan
	for kind in ["lawn", "forest_floor", "asphalt", "footpath", "paving", "gravel", "dirt", "driveway"]:
		_far_lin[kind] = Materials.average_linear(kind)
	_wild_noise.seed = plan.seed_value * 31 + 7
	_wild_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_wild_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	_wild_noise.fractal_octaves = 3
	_wild_noise.frequency = 0.011
	_stand_noise.seed = plan.seed_value * 17 + 3
	_stand_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_stand_noise.frequency = 0.018


# Every fixed colour the builder paints with, registered up front (the palette is frozen before worker threads start).
static func register_palette() -> void:
	for c in [Color(0.30, 0.31, 0.32), Color(0.9, 0.85, 0.7), Color(0.62, 0.50, 0.38), Color(0.16, 0.30, 0.18), Color(0.55, 0.12, 0.10),
			Color(0.62, 0.60, 0.56), Color(0.09, 0.11, 0.14), Color(0.42, 0.44, 0.47), Color(0.92, 0.92, 0.86), Color(0.84, 0.84, 0.78), Color(0.88, 0.70, 0.14)]:
		TintPalette.index_of(c)
	PropKit.register_palette()


# ---- one chunk ---------------------------------------------------------------------------------------------------------------------

func build(c: Vector2i, part: int) -> Dictionary:
	return _build_far(c) if part == PART_FAR else _build_near(c)


func _items(c: Vector2i) -> Dictionary:
	return plan.chunk_items.get(c, {"road_ranges": [], "nodes": [], "lots": [], "sites": [], "water": [], "bridges": [], "props": [], "wires": []})


func _build_far(c: Vector2i) -> Dictionary:
	var t0 := Time.get_ticks_usec()
	# the land and the building hulls share one mesh (and one draw call): both are plain painted colours
	var far_batch := MeshBatch.new()
	var out := {"c": c, "part": PART_FAR, "far_ground": far_batch, "far_arch": far_batch, "far_trees": PackedFloat32Array(), "far_tree_count": 0, "stats": {}}
	var items := _items(c)
	var mm := {"__far__": [], "__far_cone__": []}
	_terrain(c, out, true)
	_roads(c, out, items, true)
	_water(c, out, items, true)
	_bridges(items, out, true)
	for id: int in items.lots:
		var lot: Dictionary = plan.lots[id]
		var rng := _lot_rng(lot)
		if lot.building != "":
			_building_far(lot, out)
			for t: Dictionary in _yard_trees(lot, BuildingCatalog.get_entry(lot.building), rng):
				_add_tree(out, mm, t.kind, t.pos, t.yaw, t.scale, true)
		else:
			for t: Dictionary in _empty_trees(lot, rng):
				_add_tree(out, mm, t.kind, t.pos, t.yaw, t.scale, true)
	_road_trees(items, out, mm, true)
	_props_far(out, items)
	for p: Dictionary in _wild_plants(c, false):
		_add_tree(out, mm, p.kind, p.pos, p.yaw, p.scale, true)
	# one impostor mesh per chunk: the cone if most of its trees are conifers, the ball otherwise
	var far_list: Array = mm["__far__"]
	var cone_list: Array = mm["__far_cone__"]
	var use_cone := cone_list.size() > far_list.size()
	far_list.append_array(cone_list)
	out.far_trees = _pack_transforms(far_list)
	out.far_tree_count = far_list.size()
	var tris := far_batch.triangle_count() + far_list.size() * 44
	# the meshes are made here, on the worker, so the main thread only has to hang them on nodes
	out["meshes"] = []
	if not far_batch.is_empty():
		out.meshes.append({"key": "far_ground", "mesh": _make_mesh(far_batch)})
	if far_list.size() > 0:
		var far_mm := MultiMesh.new()
		far_mm.transform_format = MultiMesh.TRANSFORM_3D
		far_mm.mesh = TreeKit.far_cone if use_cone else TreeKit.far_mesh
		far_mm.instance_count = far_list.size()
		far_mm.buffer = out.far_trees
		out["far_mm"] = far_mm
	if not keep_batches:
		out.erase("far_ground")
		out.erase("far_arch")
		out.erase("far_trees")
	out.stats = {"build_ms": (Time.get_ticks_usec() - t0) / 1000.0, "triangles": tris}
	return out


func _build_near(c: Vector2i) -> Dictionary:
	var t0 := Time.get_ticks_usec()
	var out := {"c": c, "part": PART_NEAR, "ground": {}, "arch": {}, "props": {}, "mms": [], "interiors": [], "occluders": [], "quad_occluders": [],
		"solid": [], "walk": [], "ground_walk": PackedVector3Array(), "heightmap": PackedFloat32Array(), "stats": {}}
	var items := _items(c)
	var mm := {}                           # tree kind -> Array of Transform3D, "grass" -> Array
	_terrain(c, out, false)
	_roads(c, out, items, false)
	_road_markings(out, items)
	_water(c, out, items, false)
	_bridges(items, out, false)
	for id: int in items.lots:
		_lot(plan.lots[id], out, mm)
	_road_props(c, out, items, mm)
	_wild(c, out, mm)
	_props_near(out, items)
	_wires(out, items)
	_sites(out, items)
	_finish_mms(mm, out)
	var tris := 0
	out["meshes"] = []
	for group: String in ["ground", "arch", "props"]:
		for key: String in out[group]:
			var batch: MeshBatch = out[group][key]
			if batch.is_empty():
				continue
			tris += batch.triangle_count()
			out.meshes.append({"group": group, "key": key, "mesh": _make_mesh(batch)})
	for m: Dictionary in out.mms:
		var mm_res := MultiMesh.new()
		mm_res.transform_format = MultiMesh.TRANSFORM_3D
		if m.grass:
			mm_res.mesh = VegKit.grass_mesh
		elif TreeKit.meshes.has(m.name):
			mm_res.mesh = TreeKit.meshes[m.name]
		else:
			continue
		mm_res.instance_count = m.count
		mm_res.buffer = m.buffer
		m["mm"] = mm_res
		m.erase("buffer")
	# the ground you walk on: a heightmap for the land, and the road surfaces as a triangle mesh
	var hm := HeightMapShape3D.new()
	hm.map_width = CELLS + 1
	hm.map_depth = CELLS + 1
	hm.map_data = out.heightmap
	out["height_shape"] = hm
	if out.has("lake_map"):
		var lake_hm := HeightMapShape3D.new()
		lake_hm.map_width = CELLS + 1
		lake_hm.map_depth = CELLS + 1
		lake_hm.map_data = out.lake_map
		out["lake_shape"] = lake_hm
		out.erase("lake_map")
	if (out.ground_walk as PackedVector3Array).size() >= 3:
		var road_shape := ConcavePolygonShape3D.new()
		road_shape.set_faces(out.ground_walk)
		out["road_shape"] = road_shape
	if not keep_batches:
		out.erase("ground")
		out.erase("arch")
		out.erase("props")
		out.erase("ground_walk")
		out.erase("heightmap")
	out.stats = {"build_ms": (Time.get_ticks_usec() - t0) / 1000.0, "triangles": tris, "lots": items.lots.size()}
	return out


static func _make_mesh(batch: MeshBatch) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, batch.to_arrays())
	return mesh


func _lot_rng(lot: Dictionary) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = plan.seed_value * 100003 + int(lot.id) * 7919
	return rng


func _batch(group: Dictionary, key: String) -> MeshBatch:
	if not group.has(key):
		group[key] = MeshBatch.new()
	return group[key]


# ---- the land ------------------------------------------------------------------------------------------------------------------------

func _terrain(c: Vector2i, out: Dictionary, far: bool) -> void:
	var x0 := c.x * CS
	var z0 := c.y * CS
	var cells := FAR_CELLS if far else CELLS
	var n := cells + 1
	var step := CS / cells
	# heights with a one-cell margin all round, so the normals at the chunk's edge are computed from the neighbours' ground (no seams)
	var m := n + 2
	var h := PackedFloat32Array()
	h.resize(m * m)
	for j in m:
		for i in m:
			h[j * m + i] = plan.terrain.height(x0 + (i - 1) * step, z0 + (j - 1) * step)
	var b: MeshBatch = out.far_ground if far else _batch(out.ground, "lawn")
	var base := b.vertex_count()
	var map := PackedFloat32Array()
	var lake_map := PackedFloat32Array()
	var any_deep := false
	if not far:
		map.resize(n * n)
		lake_map.resize(n * n)
	var lawn_far: Color = _far_lin.lawn
	for j in n:
		for i in n:
			var k := (j + 1) * m + (i + 1)
			var x := x0 + i * step
			var z := z0 + j * step
			var nrm := Vector3(h[k - 1] - h[k + 1], 2.0 * step, h[k - m] - h[k + m]).normalized()
			var wild := plan.terrain.wildness(x, z)
			var col := plan.terrain.lawn_colour(x, z, wild) * _floor_tint(x, z)
			var earth := _earth_at(x, z, nrm.y)
			if not plan.occ.has(x, z, OccGrid.ROAD | OccGrid.LOT | OccGrid.BUILDING | OccGrid.PAVED | OccGrid.WATER):
				var field := plan.field_at(x, z)                       # crops and ploughed earth in the farmland
				col *= field.tint as Color
				earth = maxf(earth, float(field.earth))
			if far:
				var base_far := lawn_far.lerp(_far_lin.forest_floor, earth * 0.85)
				col = Color(base_far.r * col.r, base_far.g * col.g, base_far.b * col.b)
			else:
				col.a = 1.0 - earth * 0.85                              # the ground shader blends lawn into forest floor by this
			b.vertex(Vector3(x, h[k], z), nrm, Vector2(x, z), col)
			if not far:
				map[j * n + i] = h[k]
				# water too deep to wade: where it is more than knee-deep there is an invisible cliff for the player's body (solid layer)
				# (on a steep bank the ground drops several decimetres from one 2 m sample to the next, so the wall starts earlier there: the first sample
				# it covers is never more than about 65 cm under)
				var water := plan.water_at(x, z)
				var rise := maxf(maxf(absf(h[k + 1] - h[k]), absf(h[k] - h[k - 1])), maxf(absf(h[k + m] - h[k]), absf(h[k] - h[k - m])))
				var deep := not water.is_empty() and h[k] < float(water.level) - maxf(0.55 - rise, 0.0)
				lake_map[j * n + i] = float(water.level) + 6.0 if deep else -40.0
				any_deep = any_deep or deep
	for j in cells:
		for i in cells:
			var a := base + j * n + i
			if (i + j) % 2 == 0:
				b.tri_facing(a, a + 1, a + n + 1, Vector3.UP)
				b.tri_facing(a, a + n + 1, a + n, Vector3.UP)
			else:
				b.tri_facing(a, a + 1, a + n, Vector3.UP)
				b.tri_facing(a + 1, a + n + 1, a + n, Vector3.UP)
	if not far:
		out.heightmap = map
		if any_deep:
			out["lake_map"] = lake_map


# ---- roads ---------------------------------------------------------------------------------------------------------------------------

# Shade and leaf litter: the ground darkens and turns less yellow under dense cover.
func _floor_tint(x: float, z: float) -> Color:
	var f := plan.forest_at(x, z)
	return Color(1.0, 1.0, 1.0).lerp(Color(0.8, 0.86, 0.74), f)


# Is this point under a lake or pond? (a water's footprint in the occupancy grid is smaller than its water, so plants and rocks check the level too)
func _underwater(x: float, z: float, y: float) -> bool:
	return plan.is_underwater(x, z, y)


# How much of the terrain at this point is earth and leaf litter rather than lawn (0..1): deep in woods, on steep ground, and by the water.
func _earth_at(x: float, z: float, ny: float) -> float:
	var earth := plan.forest_at(x, z) * 0.9
	var tan_slope := sqrt(maxf(1.0 - ny * ny, 0.0)) / maxf(ny, 0.05)
	earth = maxf(earth, Geo.smoothstep01((tan_slope - 0.2) / 0.3) * 0.85)
	var creek := plan.creek_distance(Vector2(x, z))
	if creek < 12.0:
		earth = maxf(earth, 0.75 * (1.0 - Geo.smoothstep01((creek - float(plan.creek.half) - 1.0) / 6.0)))
	var water := plan.water_at(x, z)
	if not water.is_empty():
		var h := plan.terrain.height(x, z)
		earth = maxf(earth, 0.85 * Geo.smoothstep01((float(water.level) + 1.4 - h) / 1.4))
	return earth


func _painter(surface: String, p: Vector3) -> Color:
	if surface == "verge":
		return plan.terrain.lawn_colour(p.x, p.z, plan.terrain.wildness(p.x, p.z)) * _floor_tint(p.x, p.z)
	return Color.WHITE


# The far-away colour of a road surface: its material's average colour (the near version multiplies the texture by the shading instead).
func _far_painter(surface: String, p: Vector3) -> Color:
	match surface:
		"asphalt", "asphalt_marked":
			return _far_lin.asphalt
		"verge":
			var l: Color = _far_lin.lawn
			var v := plan.terrain.lawn_colour(p.x, p.z, plan.terrain.wildness(p.x, p.z)) * _floor_tint(p.x, p.z)
			return Color(l.r * v.r, l.g * v.g, l.b * v.b)
		"paving":
			return _far_lin.paving
		"gravel":
			return _far_lin.gravel
		"dirt":
			return _far_lin.dirt
	return _far_lin.footpath


func _roads(_c: Vector2i, out: Dictionary, items: Dictionary, far: bool) -> void:
	var road_batches := {}
	var painter := Callable(self, "_far_painter" if far else "_painter")
	var single := "far_ground" if far else ""
	for range_info: Array in items.road_ranges:
		plan.net.emit_road(road_batches, range_info[0], range_info[1], range_info[2], painter, single)
	for nid: int in items.nodes:
		plan.net.emit_node(road_batches, nid, painter, single)
	if far:
		var fb: MeshBatch = out.far_ground
		for key: String in road_batches:
			fb.append_batch(road_batches[key])
		return
	var faces := PackedVector3Array()
	for key: String in road_batches:
		var rb: MeshBatch = road_batches[key]
		faces.append_array(rb.walkable_faces())
		_batch(out.ground, key).append_batch(rb)
	out.ground_walk = faces


# ---- road markings -------------------------------------------------------------------------------------------------------------------

const MARK_WHITE := Color(0.84, 0.84, 0.78)
const MARK_YELLOW := Color(0.88, 0.70, 0.14)
const MARK_LIFT := 0.03                    # paint sits this far above the asphalt (a smaller step z-fights at distance)


# Lines along a kind of road: [lateral offset from the centre line, width, dash period (0 = solid), painted length per period, colour].
# Offsets are measured along the road's "left" vector, which in this world's coordinates is the right-hand side of the direction of travel.
static func _marking_lines(kind: String) -> Array:
	var h := RoadProfiles.half_of(kind)
	match kind:
		"arterial":
			return [[0.12, 0.12, 0.0, 0.0, "y"], [-0.12, 0.12, 0.0, 0.0, "y"], [h - 0.3, 0.14, 0.0, 0.0, "w"], [-(h - 0.3), 0.14, 0.0, 0.0, "w"],
				[h * 0.5, 0.12, 12.0, 4.0, "w"], [-h * 0.5, 0.12, 12.0, 4.0, "w"]]
		"collector":
			return [[0.0, 0.12, 12.0, 4.0, "y"], [h - 0.3, 0.12, 0.0, 0.0, "w"], [-(h - 0.3), 0.12, 0.0, 0.0, "w"]]
		"main":
			return [[0.12, 0.12, 0.0, 0.0, "y"], [-0.12, 0.12, 0.0, 0.0, "y"], [3.8, 0.12, 0.0, 0.0, "w"], [-3.8, 0.12, 0.0, 0.0, "w"]]
	return []


func _road_markings(out: Dictionary, items: Dictionary) -> void:
	var batch := _batch(out.ground, "painted")
	var tints := {"w": TintPalette.index_of(MARK_WHITE), "y": TintPalette.index_of(MARK_YELLOW)}
	for range_info: Array in items.road_ranges:
		var r: Dictionary = plan.net.roads[range_info[0]]
		var secs: PackedFloat32Array = r.sec_s
		var count := secs.size()
		if count < 2:
			continue
		var k0: int = range_info[1]
		var k1: int = mini(range_info[2], count - 1)
		for line: Array in _marking_lines(r.kind):
			_marking_line(batch, r, secs[k0], secs[k1], float(line[0]), float(line[1]), float(line[2]), float(line[3]), tints[line[4]])
		# where the road ends at a junction: a zebra crossing on the big roads, a stop line where this road gives way
		for end in 2:
			if (end == 0 and k0 != 0) or (end == 1 and k1 != count - 1):
				continue
			var node: Dictionary = plan.net.nodes[r.a if end == 0 else r.b]
			if node.edges.size() < 3 or r.kind in ["path", "track", "alley", "lane"]:
				continue
			var half: float = RoadProfiles.half_of(r.kind)
			var away := 1.0 if end == 0 else -1.0                   # which way along s leads away from the junction
			var s_edge: float = secs[0] if end == 0 else secs[count - 1]
			var stripes: bool = r.kind in ["arterial", "collector", "main"]
			if stripes:
				var u := -half + 0.7
				while u <= half - 0.7:
					_mark_rect(batch, r, s_edge + away * 0.7, s_edge + away * 3.7, u - 0.25, u + 0.25, tints.w)
					u += 1.0
			if plan.net.gives_way(r.id, node.id):
				# the approaching lane is the right-hand one for traffic heading to the junction
				var sign := -1.0 if end == 0 else 1.0
				var s_line := s_edge + away * (4.6 if stripes else 1.0)
				_mark_rect(batch, r, s_line, s_line + away * 0.5, minf(sign * 0.2, sign * (half - 0.3)), maxf(sign * 0.2, sign * (half - 0.3)), tints.w)


# A painted line along the road between arc lengths s_lo and s_hi, solid or dashed.
func _marking_line(batch: MeshBatch, r: Dictionary, s_lo: float, s_hi: float, off: float, width: float, period: float, paint: float, tint: int) -> void:
	var pieces := []
	if period <= 0.0:
		pieces.append([s_lo, s_hi])
	else:
		var n0 := int(floor(s_lo / period)) - 1
		var n1 := int(ceil(s_hi / period)) + 1
		for n in range(n0, n1 + 1):
			var lo := maxf(float(n) * period, s_lo)
			var hi := minf(float(n) * period + paint, s_hi)
			if hi - lo > 0.1:
				pieces.append([lo, hi])
	for piece: Array in pieces:
		var s := float(piece[0])
		while s < float(piece[1]) - 0.01:
			var e := minf(s + 3.0, float(piece[1]))
			_mark_rect(batch, r, s, e, off - width * 0.5, off + width * 0.5, tint)
			s = e


# One painted rectangle on the road surface: from arc length s_a to s_b, between lateral offsets o_a and o_b from the centre line.
func _mark_rect(batch: MeshBatch, r: Dictionary, s_a: float, s_b: float, o_a: float, o_b: float, tint: int) -> void:
	var corners := []
	for s: float in [s_a, s_b]:
		var p := Geo.point_at(r.pts, r.cum, s)
		var left := Geo.left_of(Geo.tangent_at(r.pts, r.cum, s, 1.5))
		var y := plan.net.height_at(r.id, s) + MARK_LIFT
		corners.append([Vector3(p.x + left.x * o_a, y, p.y + left.y * o_a), Vector3(p.x + left.x * o_b, y, p.y + left.y * o_b)])
	batch.add_quad([corners[0][0], corners[0][1], corners[1][1], corners[1][0]], Vector3.UP,
		[Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)], Color.WHITE, tint)


# ---- water and bridges -----------------------------------------------------------------------------------------------------------------

const WATER_FAR := Color(0.05, 0.11, 0.12)


func _water(c: Vector2i, out: Dictionary, items: Dictionary, far: bool) -> void:
	var batch: MeshBatch = out.far_ground if far else _batch(out.ground, "water")
	var col := WATER_FAR if far else Color.WHITE
	# the creek: a strip along each stretch of its centre line, wider than the channel (the banks hide the excess)
	if not plan.creek.is_empty():
		var cp: PackedVector2Array = plan.creek.pts
		var level: PackedFloat32Array = plan.creek.level
		var cum: PackedFloat32Array = plan.creek.cum
		var hw := float(plan.creek.half) + 2.0
		for k: int in items.water:
			var a := cp[k]
			var b := cp[k + 1]
			var n := Geo.left_of((b - a).normalized()) * hw
			var ya := level[k] - 0.01
			var yb := level[k + 1] - 0.01
			var p := [Vector3(a.x + n.x, ya, a.y + n.y), Vector3(a.x - n.x, ya, a.y - n.y), Vector3(b.x - n.x, yb, b.y - n.y), Vector3(b.x + n.x, yb, b.y + n.y)]
			batch.add_quad(p, Vector3.UP, [Vector2(cum[k], -hw), Vector2(cum[k], hw), Vector2(cum[k + 1], hw), Vector2(cum[k + 1], -hw)], col)
	# the lake and the ponds: the part of each disc inside this chunk
	var x0 := c.x * CS
	var z0 := c.y * CS
	var rect := PackedVector2Array([Vector2(x0, z0), Vector2(x0 + CS, z0), Vector2(x0 + CS, z0 + CS), Vector2(x0, z0 + CS)])
	for w: Dictionary in plan.waters:
		var centre: Vector2 = w.c
		var reach: float = float(w.r) * (0.82 if w.kind == "lake" else 0.92)
		var nearest := Vector2(clampf(centre.x, x0, x0 + CS), clampf(centre.y, z0, z0 + CS))
		if nearest.distance_to(centre) >= reach:
			continue
		var disc := PackedVector2Array()
		for k in 40:
			disc.append(centre + Vector2.from_angle(TAU * k / 40.0) * reach)
		for poly: PackedVector2Array in Geometry2D.intersect_polygons(rect, disc):
			var tris := Geometry2D.triangulate_polygon(poly)
			var base := batch.vertex_count()
			for q in poly:
				batch.vertex(Vector3(q.x, w.level, q.y), Vector3.UP, q, col)
			for t in range(0, tris.size(), 3):
				batch.tri_facing(base + tris[t], base + tris[t + 1], base + tris[t + 2], Vector3.UP)


# The deck of every bridge in this chunk: a thick slab under the road, and a solid parapet along each side.
func _bridges(items: Dictionary, out: Dictionary, far: bool) -> void:
	for bi: int in items.bridges:
		var br: Dictionary = plan.bridges[bi]
		var r: Dictionary = plan.net.roads[br.road]
		var w := RoadProfiles.corridor_of(r.kind)
		var batch: MeshBatch = out.far_ground if far else _batch(out.ground, "concrete")
		var col: Color = _far_lin.footpath if far else Color(0.8, 0.8, 0.78)
		var pos: PackedVector2Array = r.sec_pos
		var hs: PackedFloat32Array = r.sec_h
		var left: PackedVector2Array = r.sec_left
		var thick := 0.8
		var side_batch := _batch(out.arch, "tex:concrete_wall") if not far else batch
		for k in range(br.k0, mini(br.k1, pos.size() - 1)):
			var l0 := pos[k] + left[k] * w
			var r0 := pos[k] - left[k] * w
			var l1 := pos[k + 1] + left[k + 1] * w
			var r1 := pos[k + 1] - left[k + 1] * w
			var y0 := hs[k]
			var y1 := hs[k + 1]
			# underside, and the two outer faces
			batch.add_quad([Vector3(l0.x, y0 - thick, l0.y), Vector3(r0.x, y0 - thick, r0.y), Vector3(r1.x, y1 - thick, r1.y), Vector3(l1.x, y1 - thick, l1.y)], Vector3.DOWN,
				[Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)], col)
			var nl := Vector3(left[k].x, 0, left[k].y)
			batch.add_quad([Vector3(l0.x, y0, l0.y), Vector3(l1.x, y1, l1.y), Vector3(l1.x, y1 - thick, l1.y), Vector3(l0.x, y0 - thick, l0.y)], nl,
				[Vector2(0, 0), Vector2(3, 0), Vector2(3, thick), Vector2(0, thick)], col)
			batch.add_quad([Vector3(r1.x, y1, r1.y), Vector3(r0.x, y0, r0.y), Vector3(r0.x, y0 - thick, r0.y), Vector3(r1.x, y1 - thick, r1.y)], -nl,
				[Vector2(0, 0), Vector2(3, 0), Vector2(3, thick), Vector2(0, thick)], col)
			if far:
				continue
			# the parapet on each side
			for sd in [1.0, -1.0]:
				var a: Vector2 = pos[k] + left[k] * (w - 0.12) * sd
				var b: Vector2 = pos[k + 1] + left[k + 1] * (w - 0.12) * sd
				var mid := (a + b) * 0.5
				var d := b - a
				var yaw := atan2(-d.y, d.x)
				var y_mid := (y0 + y1) * 0.5 + 0.12 + 0.55
				side_batch.add_box(Vector3(mid.x, y_mid, mid.y), Vector3(d.length() + 0.05, 1.1, 0.25), yaw, Color.WHITE, 0)
				out.solid.append({"shape": _box_shape(Vector3(d.length() + 0.05, 1.1, 0.25)), "xf": Transform3D(Basis(Vector3.UP, yaw), Vector3(mid.x, y_mid, mid.y))})


# Street trees in the verges, placed by walking along each road from its start, so every chunk (and both LODs of it) agree on what stands
# where without asking their neighbours.
func _road_trees(items: Dictionary, out: Dictionary, mm: Dictionary, far: bool) -> void:
	for range_info: Array in items.road_ranges:
		var r: Dictionary = plan.net.roads[range_info[0]]
		var profile: Dictionary = RoadProfiles.PROFILES[r.kind]
		if not profile.trees:
			continue
		var secs: PackedFloat32Array = r.sec_s
		var s_hi: float = secs[range_info[2]]
		var s_lo: float = secs[range_info[1]]
		var side: Array = profile.side
		var verge_mid: float = (float(side[2][0]) + float(side[3][0])) * 0.5
		var s := 8.0
		var k := 0
		while s < s_hi:
			k += 1
			var gap := 11.0 + 4.5 * Geo.hash01(r.id, k, plan.seed_value)
			if s >= s_lo and s > float(r.trim[0]) + 6.0 and s < float(r.len) - float(r.trim[1]) - 6.0:
				var dir_side := 1.0 if Geo.hash01(r.id, k, 7) < 0.5 else -1.0
				var p := Geo.point_at(r.pts, r.cum, s)
				var t := Geo.tangent_at(r.pts, r.cum, s, 2.0)
				var pos := p + Geo.left_of(t) * dir_side * verge_mid
				if not plan.occ.has(pos.x, pos.y, OccGrid.PAVED) and _street_tree_clear(r, s):
					var roll := Geo.hash01(r.id, k, 11)
					var kind := "dead_a" if roll < 0.1 else ("street_a" if roll < 0.55 else "street_b")
					_add_tree(out, mm, kind, Vector3(pos.x, plan.net.height_at(r.id, s) + float(side[3][1]), pos.y), Geo.hash01(r.id, k, 13) * TAU,
						0.85 + 0.3 * Geo.hash01(r.id, k, 17), far)
			s += gap


func _street_tree_clear(road: Dictionary, s: float) -> bool:
	var profile: Dictionary = RoadProfiles.PROFILES[road.kind]
	if profile.lamp_gap > 0.0:
		var near := fposmod(s, float(profile.lamp_gap))
		if absf(near - float(profile.lamp_gap) * 0.5) < 3.5:
			return false
	return true


# Street lamps and weeds along the kerbs (near only).
func _road_props(_c: Vector2i, out: Dictionary, items: Dictionary, mm: Dictionary) -> void:
	_road_trees(items, out, mm, false)
	var props := _batch(out.props, "painted")
	var lamp_tint := TintPalette.index_of(Color(0.30, 0.31, 0.32))
	var head_tint := TintPalette.index_of(Color(0.9, 0.85, 0.7))
	for range_info: Array in items.road_ranges:
		var r: Dictionary = plan.net.roads[range_info[0]]
		var profile: Dictionary = RoadProfiles.PROFILES[r.kind]
		var secs: PackedFloat32Array = r.sec_s
		var s_lo: float = secs[range_info[1]]
		var s_hi: float = secs[range_info[2]]
		var side: Array = profile.side
		var verge_mid: float = (float(side[2][0]) + float(side[3][0])) * 0.5
		var lamp_gap: float = profile.lamp_gap
		if lamp_gap > 0.0:
			var i := 0
			while true:
				var s := lamp_gap * (0.5 + i)
				i += 1
				if s >= s_hi:
					break
				if s < s_lo or s < float(r.trim[0]) + 4.0 or s > float(r.len) - float(r.trim[1]) - 4.0:
					continue
				var dir_side := 1.0 if i % 2 == 0 else -1.0
				var p := Geo.point_at(r.pts, r.cum, s)
				var t := Geo.tangent_at(r.pts, r.cum, s, 2.0)
				var nrm := Geo.left_of(t) * dir_side
				var base_pos := p + nrm * verge_mid
				var y := plan.net.height_at(r.id, s) + float(side[3][1])
				_lamp(out, props, base_pos, y, -nrm, lamp_tint, head_tint)
		# weeds along the kerb and footpath edges
		var w := s_lo
		var wk := 0
		while w < s_hi:
			wk += 1
			var rr := Geo.hash01(r.id, wk, 31)
			var count := 1 + int(Geo.hash01(r.id, wk, 37) * 3.0)
			var p := Geo.point_at(r.pts, r.cum, w)
			var t := Geo.tangent_at(r.pts, r.cum, w, 2.0)
			var lat: float = float(side[1][0]) + 0.1 if rr < 0.4 else (float(side[3][0]) + 0.05 if rr < 0.7 else float(side[4][0]) - 0.05)
			for q in count:
				var sd := 1.0 if Geo.hash01(r.id, wk, 41 + q) < 0.5 else -1.0
				var pos := p + Geo.left_of(t) * sd * lat + t * (Geo.hash01(r.id, wk, 43 + q) - 0.5) * 0.8
				if float(profile.corridor) > 3.0:
					_add_grass(mm, Vector3(pos.x, plan.net.height_at(r.id, w) + float(side[3][1]), pos.y), 0.3 + 0.3 * Geo.hash01(r.id, wk, 47 + q), Geo.hash01(r.id, wk, 53 + q) * TAU)
			w += 2.0 + 5.0 * Geo.hash01(r.id, wk, 59)


func _lamp(out: Dictionary, props: MeshBatch, base_pos: Vector2, y: float, toward_road: Vector2, pole_tint: int, head_tint: int) -> void:
	var yaw := atan2(-toward_road.y, toward_road.x)
	var along := Vector3(toward_road.x, 0.0, toward_road.y)
	props.add_box(Vector3(base_pos.x, y + 3.5, base_pos.y), Vector3(0.14, 7.0, 0.14), 0.0, Color.WHITE, pole_tint)
	props.add_box(Vector3(base_pos.x, y + 6.95, base_pos.y) + along * 0.7, Vector3(1.4, 0.08, 0.08), yaw, Color.WHITE, pole_tint)
	props.add_box(Vector3(base_pos.x, y + 6.85, base_pos.y) + along * 1.3, Vector3(0.5, 0.14, 0.28), yaw, Color.WHITE, head_tint)
	out.solid.append({"shape": _box_shape(Vector3(0.14, 7.0, 0.14)), "xf": Transform3D(Basis(), Vector3(base_pos.x, y + 3.5, base_pos.y))})


# ---- one lot -------------------------------------------------------------------------------------------------------------------------

func _lot(lot: Dictionary, out: Dictionary, mm: Dictionary) -> void:
	var rng := _lot_rng(lot)
	if lot.building != "":
		_building(lot, out)
		if _has_lawn_yard(lot):
			_yard(lot, out, mm, rng)
		else:
			if lot.get("yard", "lawn") == "paved":
				_paved_yard(lot, out, mm, rng)
			# neglected shops and works are overgrown too: ivy up the walls
			var level: int = lot.get("overgrowth", 0)
			var entry := BuildingCatalog.get_entry(lot.building)
			if level > 0 and entry.has("width") and entry.get("storeys", 1) <= 2:
				_ivy(lot, out, entry, rng, level)
	else:
		_empty_lot(lot, out, mm, rng)


# Houses have gardens; shops standing on the footpath and buildings with a car park or works yard in front do not.
func _has_lawn_yard(lot: Dictionary) -> bool:
	return lot.get("yard", "lawn") == "lawn" and not lot.get("urban", false)


# The ground in front of a shop, school or warehouse: asphalt (or gravel, or concrete) from the footpath to the building, with parking
# bays marked on it if the lot asks for them, and a few weeds along its edges.
func _paved_yard(lot: Dictionary, out: Dictionary, mm: Dictionary, rng: RandomNumberGenerator) -> void:
	var quad: PackedVector2Array = lot.quad
	var h: float = lot.h
	var out_dir: Vector2 = -(lot.face as Vector2)
	var axis: Vector2 = lot.axis
	var front_mid := (quad[0] + quad[1]) * 0.5
	var hw: float = float(lot.hw) - 0.3
	var length: float = float(lot.setback) - 0.5
	if length < 2.0:
		return
	var key := String(lot.paving)
	_flat_rect(out.ground, key, front_mid + out_dir * 0.2, axis, hw, length, out_dir, h + 0.03)
	if lot.get("bays", false):
		_parking_bays(out.ground, front_mid + out_dir * 0.2, axis, hw, out_dir, length, h + 0.06)
	# weeds pushing up along the edges
	for k in rng.randi_range(6, 14):
		var u := rng.randf_range(-hw, hw)
		var v: float = rng.randf_range(0.0, length)
		if rng.randf() < 0.5:
			v = rng.randf_range(0.0, 0.6) if rng.randf() < 0.5 else rng.randf_range(length - 0.6, length)
		var p := front_mid + out_dir * 0.2 + axis * u + out_dir * v
		_add_grass(mm, Vector3(p.x, h + 0.03, p.y), rng.randf_range(0.5, 0.9), rng.randf() * TAU)


# Painted bay lines: one row of bays across the paving beside the building, or two rows with an aisle between them if there is room.
func _parking_bays(ground: Dictionary, centre: Vector2, axis: Vector2, hw: float, dir: Vector2, length: float, y: float) -> void:
	var batch := _batch(ground, "painted")
	var white := TintPalette.index_of(Color(0.92, 0.92, 0.86))
	var bay_w := 2.7
	var bay_l := 5.4
	var rows := []
	if length >= 17.0:
		rows = [[0.8, 0.8 + bay_l], [length - 0.8 - bay_l, length - 0.8]]
	elif length >= 8.0:
		rows = [[length - 0.8 - bay_l, length - 0.8]]
	var n := int(floor((2.0 * hw - 1.0) / bay_w))
	if n < 1:
		return
	var u0 := -n * bay_w * 0.5
	for row: Array in rows:
		for k in n + 1:
			var u := u0 + k * bay_w
			var a := centre + axis * (u - 0.05) + dir * float(row[0])
			var b := centre + axis * (u + 0.05) + dir * float(row[0])
			var c := centre + axis * (u + 0.05) + dir * float(row[1])
			var d := centre + axis * (u - 0.05) + dir * float(row[1])
			batch.add_quad([Vector3(a.x, y, a.y), Vector3(b.x, y, b.y), Vector3(c.x, y, c.y), Vector3(d.x, y, d.y)], Vector3.UP,
				[Vector2(0, 0), Vector2(0.1, 0), Vector2(0.1, 1), Vector2(0, 1)], Color.WHITE, white)


# The building's low-poly hull for the far-away version of its chunk, painted in plain colours.
func _building_far(lot: Dictionary, out: Dictionary) -> void:
	var kit := BuildingKit.get_kit(lot.building)
	if kit.is_empty():
		return
	var origin: Vector2 = lot.origin
	var xf := Transform3D(Basis(Vector3.UP, float(lot.yaw)), Vector3(origin.x, float(lot.h), origin.y))
	var style: Dictionary = lot.style
	var batch: MeshBatch = out.far_arch
	var window := TintPalette.index_of(Color(0.09, 0.11, 0.14))
	var concrete := TintPalette.index_of(Color(0.62, 0.60, 0.56))
	for surface: String in kit.lod:
		var tint := 0
		match surface:
			"ext_wall":
				tint = style.i_wall_far
			"roof":
				tint = style.i_roof_far
			"trim":
				tint = style.i_trim
			"door":
				tint = style.i_door
			"garage_door":
				tint = style.i_garage
			"glass_lod":
				tint = window
			"awning", "sign":
				tint = style.i_accent
			"metal":
				tint = concrete
			"porch":
				tint = concrete
		batch.append_mesh(kit.lod[surface], xf, tint)


func _building(lot: Dictionary, out: Dictionary) -> void:
	var kit := BuildingKit.get_kit(lot.building)
	if kit.is_empty():
		return
	var origin: Vector2 = lot.origin
	var h: float = lot.h
	var xf := Transform3D(Basis(Vector3.UP, float(lot.yaw)), Vector3(origin.x, h, origin.y))
	var style: Dictionary = lot.style
	var arch: Dictionary = out.arch
	for surface: String in kit.ext:
		var bkey := "painted"
		var tint := 0
		match surface:
			"ext_wall":
				bkey = "tex:" + String(style.wall)
				tint = style.i_wall
			"roof":
				bkey = "tex:" + String(style.roof_kind)
				tint = style.i_roof
			"trim":
				tint = style.i_trim
			"porch":
				tint = TintPalette.index_of(Color(0.62, 0.60, 0.56))
			"garage_door":
				tint = style.i_garage
			"door":
				tint = style.i_door
			"awning", "sign":
				tint = style.i_accent
			"metal":
				tint = TintPalette.index_of(Color(0.42, 0.44, 0.47))
		_batch(arch, bkey).append_mesh(kit.ext[surface], xf, tint)
	for surface: String in kit.glass:
		_batch(arch, "glass").append_mesh(kit.glass[surface], xf, 0)
	if kit.interior != null:
		out.interiors.append({"key": lot.building, "xf": xf, "style": style})
	if kit.occluder != null:
		out.occluders.append({"occluder": kit.occluder, "xf": xf})
	if kit.solid != null:
		out.solid.append({"shape": kit.solid, "xf": xf})
	if kit.walk != null:
		out.walk.append({"shape": kit.walk, "xf": xf})
	# the driveway and the path to the door
	var ground: Dictionary = out.ground
	var out_dir: Vector2 = -(lot.face as Vector2)
	var xaxis: Vector2 = lot.xaxis
	var front_pt: Vector2 = origin + (lot.face as Vector2) * float(lot.setback)
	var drive: Dictionary = lot.drive
	if not drive.is_empty():
		var dc: Vector2 = front_pt + xaxis * float(drive.x)
		_flat_rect(ground, "concrete", dc, xaxis, float(drive.width) * 0.5, float(drive.length), out_dir, h + 0.035)
	if float(lot.path_len) > 0.5 and lot.get("yard", "lawn") == "lawn":
		var door_c: Vector2 = front_pt + xaxis * float(lot.door_x)
		_flat_rect(ground, "concrete", door_c, xaxis, 0.6, float(lot.path_len), out_dir, h + 0.03)
	# fences
	var fence_tint := TintPalette.index_of(Color(0.62, 0.50, 0.38))
	for f: Array in lot.get("fence", []):
		_fence(out, f[0], f[1], h, fence_tint)
	# farms have post-and-rail fences along the road instead of privacy fences
	if lot.get("zone", "") == "farm":
		_rail_fence(lot, out)
	# the bin
	if lot.has("bin"):
		var bp: Vector2 = lot.bin
		var props := _batch(out.props, "painted")
		props.add_box(Vector3(bp.x, h + 0.52, bp.y), Vector3(0.58, 1.0, 0.72), float(lot.yaw), Color.WHITE, TintPalette.index_of(Color(0.16, 0.30, 0.18)))
		props.add_box(Vector3(bp.x, h + 1.05, bp.y), Vector3(0.62, 0.06, 0.76), float(lot.yaw), Color.WHITE, TintPalette.index_of(Color(0.55, 0.12, 0.10)))
		out.solid.append({"shape": _box_shape(Vector3(0.58, 1.0, 0.72)), "xf": Transform3D(Basis(Vector3.UP, float(lot.yaw)), Vector3(bp.x, h + 0.52, bp.y))})


# A post-and-rail fence along a lot's road frontage, with a gap for the gate where the drive is.
func _rail_fence(lot: Dictionary, out: Dictionary) -> void:
	var quad: PackedVector2Array = lot.quad
	var a := quad[0]
	var b := quad[1]
	var length := a.distance_to(b)
	if length < 6.0:
		return
	var dir := (b - a) / length
	var batch := _batch(out.props, "painted")
	var tint := TintPalette.index_of(PropKit.COLOURS["p_wood"])
	var gate := Vector2(1e9, 1e9)
	var drive: Dictionary = lot.drive
	if not drive.is_empty():
		var origin: Vector2 = lot.origin
		var front_pt: Vector2 = origin + (lot.face as Vector2) * float(lot.setback)
		gate = front_pt + (lot.xaxis as Vector2) * float(drive.x)
	var seg := 2.6
	var count := int(floor(length / seg))
	var yaw := atan2(-dir.y, dir.x)
	for i in range(count + 1):
		var p0 := a + dir * (i * seg)
		var py := plan.terrain.height(p0.x, p0.y)
		if p0.distance_to(gate) > 3.0:
			batch.add_box(Vector3(p0.x, py + 0.65, p0.y), Vector3(0.13, 1.3, 0.13), 0.0, Color.WHITE, tint)
		if i < count:
			var p1 := a + dir * ((i + 1) * seg)
			var mid := (p0 + p1) * 0.5
			if mid.distance_to(gate) < 3.4:
				continue
			var py1 := plan.terrain.height(p1.x, p1.y)
			var pitch := atan2(py1 - py, seg)
			for rail_h: float in [0.55, 1.05]:
				var y_mid := (py + py1) * 0.5 + rail_h
				var rail_xf := Transform3D(Basis(Vector3.UP, yaw) * Basis(Vector3(0, 0, 1), pitch), Vector3(mid.x, y_mid, mid.y))
				var rail := MeshBatch.new()
				rail.add_box(Vector3.ZERO, Vector3(seg, 0.09, 0.07), 0.0, Color.WHITE, tint)
				batch.append_mesh({"v": rail.verts, "n": rail.normals, "uv": rail.uvs, "c": rail.colors, "i": rail.indices, "uv2": rail.uv2s}, rail_xf, tint)
			out.solid.append({"shape": _box_shape(Vector3(seg, 1.2, 0.1)), "xf": Transform3D(Basis(Vector3.UP, yaw), Vector3(mid.x, (py + py1) * 0.5 + 0.6, mid.y))})


# A flat rectangle of ground-level paving: centred on `centre` across `axis` (half width hw), running `length` metres in `dir`.
func _flat_rect(group: Dictionary, key: String, centre: Vector2, axis: Vector2, hw: float, length: float, dir: Vector2, y: float) -> void:
	var b := _batch(group, key)
	var a0 := centre - axis * hw
	var a1 := centre + axis * hw
	var b0 := a0 + dir * length
	var b1 := a1 + dir * length
	var p := [Vector3(a0.x, y, a0.y), Vector3(a1.x, y, a1.y), Vector3(b1.x, y, b1.y), Vector3(b0.x, y, b0.y)]
	var uvs := [Vector2(-hw, 0.0), Vector2(hw, 0.0), Vector2(hw, length), Vector2(-hw, length)]
	b.add_quad(p, Vector3.UP, uvs)


func _fence(out: Dictionary, a: Vector2, b: Vector2, h: float, tint: int) -> void:
	var d := b - a
	var length := d.length()
	if length < 0.5:
		return
	var mid := (a + b) * 0.5
	var yaw := atan2(-d.y, d.x)
	var batch := _batch(out.arch, "tex:siding")
	var y_mid := h + 0.75
	batch.add_box(Vector3(mid.x, y_mid, mid.y), Vector3(length, 2.1, 0.09), yaw, Color.WHITE, tint)
	out.solid.append({"shape": _box_shape(Vector3(length, 2.1, 0.09)), "xf": Transform3D(Basis(Vector3.UP, yaw), Vector3(mid.x, y_mid, mid.y))})
	out.quad_occluders.append({"size": Vector2(length, 1.8), "xf": Transform3D(Basis(Vector3.UP, yaw), Vector3(mid.x, h + 0.9, mid.y))})


# ---- vegetation ----------------------------------------------------------------------------------------------------------------------

static func _in_quad(q: PackedVector2Array, s: float, t: float) -> Vector2:
	return q[0].lerp(q[1], s).lerp(q[3].lerp(q[2], s), t)


# The trees of an empty plot. (Used by both parts of a chunk, which must agree on them: the random numbers are drawn in the same order.)
func _empty_trees(lot: Dictionary, rng: RandomNumberGenerator) -> Array:
	var quad: PackedVector2Array = lot.quad
	var trees := []
	for k in rng.randi_range(2, 5):
		var p := _in_quad(quad, rng.randf_range(0.1, 0.9), rng.randf_range(0.1, 0.9))
		var kind := "shade_a" if rng.randf() < 0.3 else ("shade_b" if rng.randf() < 0.4 else "street_b")
		trees.append({"kind": kind, "pos": Vector3(p.x, plan.terrain.height(p.x, p.y), p.y), "yaw": rng.randf() * TAU, "scale": rng.randf_range(0.8, 1.15)})
	return trees


func _empty_lot(lot: Dictionary, out: Dictionary, mm: Dictionary, rng: RandomNumberGenerator) -> void:
	var quad: PackedVector2Array = lot.quad
	for t: Dictionary in _empty_trees(lot, rng):
		_add_tree(out, mm, t.kind, t.pos, t.yaw, t.scale, false)
	for k in rng.randi_range(14, 30):
		var p := _in_quad(quad, rng.randf(), rng.randf())
		_add_grass(mm, Vector3(p.x, plan.terrain.height(p.x, p.y), p.y), rng.randf_range(0.7, 1.3), rng.randf() * TAU)


# A house lot's frame: u runs along the house's own x axis from its origin, v runs away from the road from the lot's front edge.
func _lot_u_range(lot: Dictionary) -> Vector2:
	var origin: Vector2 = lot.origin
	var xaxis: Vector2 = lot.xaxis
	var lo := 1e9
	var hi := -1e9
	for q: Vector2 in lot.quad:
		var u := (q - origin).dot(xaxis)
		lo = minf(lo, u)
		hi = maxf(hi, u)
	return Vector2(lo, hi)


# The trees in a house's yard: maybe one in front, one or two behind.
func _yard_trees(lot: Dictionary, entry: Dictionary, rng: RandomNumberGenerator) -> Array:
	var origin: Vector2 = lot.origin
	var xaxis: Vector2 = lot.xaxis
	var out_dir: Vector2 = -(lot.face as Vector2)
	var setback: float = lot.setback
	var depth: float = lot.depth
	var range_u := _lot_u_range(lot)
	var drive: Dictionary = lot.drive
	var door_u: float = float(lot.door_x)
	var front_house_v := setback - maxf(float(entry.max_z), 0.0)
	var back_house_v := setback - float(entry.min_z)
	var trees := []
	if rng.randf() < 0.55 and front_house_v > 6.0:
		for attempt in 8:
			var u := rng.randf_range(range_u.x + 2.5, range_u.y - 2.5)
			var v := rng.randf_range(2.5, front_house_v - 3.5)
			if not drive.is_empty() and absf(u - float(drive.x)) < float(drive.width) * 0.5 + 2.5:
				continue
			if absf(u - door_u) < 3.0:
				continue
			var p := origin + xaxis * u + out_dir * (v - setback)
			var kind := "shade_b" if rng.randf() < 0.3 else ("street_a" if rng.randf() < 0.5 else "street_b")
			trees.append({"kind": kind, "pos": Vector3(p.x, plan.terrain.height(p.x, p.y), p.y), "yaw": rng.randf() * TAU, "scale": rng.randf_range(0.85, 1.15)})
			break
	for k in rng.randi_range(1, 2):
		var lo_v := back_house_v + 4.0
		var hi_v := depth - 3.0
		if lo_v >= hi_v:
			break
		var p := origin + xaxis * rng.randf_range(range_u.x + 3.0, range_u.y - 3.0) + out_dir * (rng.randf_range(lo_v, hi_v) - setback)
		var kind := ("shade_a" if rng.randf() < 0.5 else "shade_b") if rng.randf() < 0.6 else "street_a"
		trees.append({"kind": kind, "pos": Vector3(p.x, plan.terrain.height(p.x, p.y), p.y), "yaw": rng.randf() * TAU, "scale": rng.randf_range(0.85, 1.15)})
	return trees


func _yard(lot: Dictionary, out: Dictionary, mm: Dictionary, rng: RandomNumberGenerator) -> void:
	var entry := BuildingCatalog.get_entry(lot.building)
	var origin: Vector2 = lot.origin
	var xaxis: Vector2 = lot.xaxis
	var face: Vector2 = lot.face
	var out_dir := -face
	var setback: float = lot.setback
	var depth: float = lot.depth
	var level: int = lot.get("overgrowth", 0)
	var min_x: float = entry.min_x
	var max_x: float = entry.max_x
	var door_u: float = float(lot.door_x)
	var drive: Dictionary = lot.drive
	var fp: Dictionary = lot.footprint
	var range_u := _lot_u_range(lot)
	var front_house_v := setback - maxf(float(entry.max_z), 0.0)      # where the porch begins, measured from the front edge
	var back_house_v := setback - float(entry.min_z)
	for t: Dictionary in _yard_trees(lot, entry, rng):
		_add_tree(out, mm, t.kind, t.pos, t.yaw, t.scale, false)
	# bushes along the front of the house, merged into the chunk's foliage mesh
	var bush_batch := _batch(out.arch, "foliage_tree")
	for k in rng.randi_range(2, 4):
		var u := rng.randf_range(min_x + 0.8, max_x - 0.8) if entry.get("garage") == null else rng.randf_range(min_x + 0.8, min_x + float(entry.width) - 0.8)
		if absf(u - door_u) < 2.4:
			continue
		var p := origin + xaxis * u + face * 1.0                       # a metre in front of the wall
		var kind := "bush_a" if rng.randf() < 0.6 else "bush_b"
		var xf := Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * rng.randf_range(0.85, 1.15)), Vector3(p.x, plan.terrain.height(p.x, p.y), p.y))
		bush_batch.append_mesh(TreeKit.packed[kind], xf, 0)
	# long grass, thicker the wilder the yard
	var patches: int = [1, 7, 22][level]
	var fp_u: float = ((fp.centre as Vector2) - origin).dot(xaxis)
	for pi in patches:
		var cu := rng.randf_range(range_u.x + 0.5, range_u.y - 0.5)
		var cv := rng.randf_range(0.5, depth - 0.5)
		var radius := rng.randf_range(0.8, 2.2) * (1.0 + 0.3 * level)
		for k in rng.randi_range(8, 18):
			var u := cu + rng.randf_range(-radius, radius)
			var v := cv + rng.randf_range(-radius, radius)
			if v < 0.2 or v > depth - 0.2:
				continue
			if not drive.is_empty() and absf(u - float(drive.x)) < float(drive.width) * 0.5 + 0.2 and v < float(drive.length) + 0.5:
				continue
			if absf(u - door_u) < 0.9 and v < front_house_v:
				continue
			if absf(u - fp_u) < float(fp.hw) + 0.2 and v > front_house_v - 0.2 and v < back_house_v + 0.2:
				continue
			var p := origin + xaxis * u + out_dir * (v - setback)
			var edge := 1.0 - Vector2(u - cu, v - cv).length() / (radius * 1.42)
			_add_grass(mm, Vector3(p.x, plan.terrain.height(p.x, p.y), p.y), rng.randf_range(0.6, 1.0) * (0.7 + 0.6 * edge) * (1.0 + 0.2 * level), rng.randf() * TAU)
	# ivy on the walls of neglected houses
	if level > 0 and entry.has("width"):
		_ivy(lot, out, entry, rng, level)


func _ivy(lot: Dictionary, out: Dictionary, entry: Dictionary, rng: RandomNumberGenerator, level: int) -> void:
	var b := _batch(out.arch, "ivy")
	var origin: Vector2 = lot.origin
	var xf := Transform3D(Basis(Vector3.UP, float(lot.yaw)), Vector3(origin.x, float(lot.h), origin.y))
	var half_w: float = float(entry.width) * 0.5
	var depth: float = entry.depth
	var door_x: float = entry.door_x
	var garage_side := 0.0
	if entry.get("garage") != null:
		garage_side = signf(float((entry.garage as Dictionary).door_x))
	for k in [0, rng.randi_range(1, 3), rng.randi_range(3, 6)][level]:
		var wall: String = ["front", "front", "left", "right"][rng.randi_range(0, 3)]
		if (wall == "left" and garage_side < 0.0) or (wall == "right" and garage_side > 0.0):
			wall = "front"
		var width := rng.randf_range(0.8, 2.2)
		var at: float
		if wall == "front":
			at = rng.randf_range(-half_w + width * 0.5, half_w - width * 0.5)
			if absf(at - door_x) < 0.6 + width * 0.5:
				continue
		else:
			at = rng.randf_range(width * 0.5 + 0.3, depth - width * 0.5 - 0.3)
		var height := rng.randf_range(1.4, 2.9) if level == 1 else rng.randf_range(2.2, 2.95)
		var origin_l: Vector3
		var across: Vector3
		var outv: Vector3
		if wall == "front":
			origin_l = Vector3(at, 0.0, 0.03)
			across = Vector3.RIGHT
			outv = Vector3.BACK
		elif wall == "left":
			origin_l = Vector3(-half_w - 0.03, 0.0, -at)
			across = Vector3.FORWARD
			outv = Vector3.LEFT
		else:
			origin_l = Vector3(half_w + 0.03, 0.0, -at)
			across = Vector3.BACK
			outv = Vector3.RIGHT
		for strip in rng.randi_range(2, 4):
			var w := width * rng.randf_range(0.45, 0.8)
			var hh := height * rng.randf_range(0.6, 1.0)
			var centre := origin_l + across * rng.randf_range(-width * 0.3, width * 0.3) + outv * (0.01 * strip)
			var lean := across * rng.randf_range(-0.25, 0.25) * hh / 2.5
			var bl := centre - across * w * 0.5
			var br := centre + across * w * 0.5
			var tl := bl + Vector3.UP * hh + lean
			var tr := br + Vector3.UP * hh + lean
			var corners := [xf * tl, xf * tr, xf * br, xf * bl]
			var n := xf.basis * outv
			var shades := [1.0, 1.0, 0.65, 0.65]
			var base := b.vertex_count()
			var uvs := [Vector2(0, -hh), Vector2(1, -hh), Vector2(1, 0), Vector2(0, 0)]
			for i in 4:
				b.vertex(corners[i], n, uvs[i], Color(shades[i], shades[i], shades[i]), 0, 1.0)
			b.quad_facing(base, base + 1, base + 2, base + 3, n)
			b.quad_facing(base, base + 3, base + 2, base + 1, -n)       # seen from behind too


# ---- woodland and meadows ------------------------------------------------------------------------------------------------------------

const WILD_CELL := 4.0
# what grows in each kind of cover (see Districts.COVER_RECTS): [species, weight]
const WILD_MIXES := {
	1: [["oak_f", 4.5], ["birch_f", 3.0], ["shade_b", 1.0], ["shade_a", 0.6], ["street_b", 0.8], ["dead_a", 0.2]],
	2: [["pine_a", 3.0], ["pine_b", 2.5], ["spruce_a", 3.5], ["birch_f", 0.6], ["oak_f", 0.3]],
	3: [["oak_f", 2.5], ["birch_f", 2.0], ["pine_a", 1.5], ["pine_b", 1.0], ["spruce_a", 1.0], ["shade_b", 0.8], ["dead_a", 0.15]],
	4: [["shade_a", 1.6], ["shade_b", 1.6], ["street_a", 1.2], ["oak_f", 1.8], ["birch_f", 1.0], ["dead_a", 0.3]],
}


# The wild plants whose 4 m cell lies in chunk `c`: trees, and with `under` the bushes and ferns between them. Cells are fixed to the
# world and every random number comes from the cell's own hash, so the two parts of a chunk, and its neighbours, agree without asking.
# [{kind, pos, yaw, scale, under}]
func _wild_plants(c: Vector2i, under: bool) -> Array:
	var found := []
	var cells := int(CS / WILD_CELL)
	var half := WorldPlan.HALF
	var occ := plan.occ
	var blockers := OccGrid.ROAD | OccGrid.BUILDING | OccGrid.LOT | OccGrid.WATER | OccGrid.PAVED | OccGrid.CLEAR
	for jz in cells:
		for jx in cells:
			var cx := c.x * cells + jx
			var cz := c.y * cells + jz
			var x0 := cx * WILD_CELL
			var z0 := cz * WILD_CELL
			var mx := x0 + WILD_CELL * 0.5
			var mz := z0 + WILD_CELL * 0.5
			if absf(mx) > half - 4.0 or absf(mz) > half - 4.0:
				continue
			var density := plan.tree_density_at(mx, mz)
			if density < 0.004:
				continue
			var clump := clampf(1.0 + 1.1 * _wild_noise.get_noise_2d(mx, mz), 0.0, 1.9)
			var is_tree := Geo.hash01(cx, cz, 101) < density * 0.64 * clump
			var is_under := under and not is_tree and Geo.hash01(cx, cz, 103) < minf(density * 0.55 * clump, 0.7)
			if not is_tree and not is_under:
				continue
			var x := x0 + WILD_CELL * (0.1 + 0.8 * Geo.hash01(cx, cz, 105))
			var z := z0 + WILD_CELL * (0.1 + 0.8 * Geo.hash01(cx, cz, 107))
			# keep off the roads, houses, yards and water, with a little room round the trunk
			if occ.has(x, z, blockers) or occ.has(x + 2.2, z, blockers) or occ.has(x - 2.2, z, blockers) or occ.has(x, z + 2.2, blockers) or occ.has(x, z - 2.2, blockers):
				continue
			var y := plan.terrain.height(x, z)
			if plan.is_underwater(x, z, y, 0.35):
				continue
			var mix := plan.tree_mix_at(x, z)
			var yaw := Geo.hash01(cx, cz, 109) * TAU
			if is_tree:
				if plan.terrain.slope(x, z, 3.0) > 0.85:
					continue
				var kind := _pick_species(WILD_MIXES[mix], x, z, Geo.hash01(cx, cz, 111))
				found.append({"kind": kind, "pos": Vector3(x, y, z), "yaw": yaw, "scale": 0.8 + 0.5 * Geo.hash01(cx, cz, 113), "under": false})
			else:
				var r := Geo.hash01(cx, cz, 115)
				var kind2 := "fern_a" if r < (0.75 if mix == 2 else 0.5) else ("shrub_c" if r < 0.85 else "bush_b")
				found.append({"kind": kind2, "pos": Vector3(x, y, z), "yaw": yaw, "scale": 0.75 + 0.6 * Geo.hash01(cx, cz, 117), "under": true})
	return found


# A species from a weighted list, with each species' weight swelled and shrunk by its own slow noise so that they grow in stands.
func _pick_species(weighted: Array, x: float, z: float, roll: float) -> String:
	var total := 0.0
	var w := []
	for i in weighted.size():
		var stand := 0.25 + 1.5 * (0.5 + 0.5 * _stand_noise.get_noise_3d(x, z, 41.0 * (i + 1)))
		var wi: float = float((weighted[i] as Array)[1]) * stand
		w.append(wi)
		total += wi
	var r := roll * total
	for i in weighted.size():
		r -= float(w[i])
		if r <= 0.0:
			return (weighted[i] as Array)[0]
	return (weighted[weighted.size() - 1] as Array)[0]


# Rocks (more on slopes and by the creek), fallen logs and stumps in the woods: at most one thing per cell, from the cell's own hash.
func _wild_prop(_c: Vector2i, cx: int, cz: int, _mx: float, _mz: float, out: Dictionary, batch: MeshBatch) -> void:
	var w := wild_prop_in_cell(cx, cz)
	if w.is_empty():
		return
	var xf := Transform3D(Basis(Vector3.UP, float(w.yaw)).scaled(Vector3.ONE * float(w.scale)), w.pos)
	PropKit.add(batch, w.kind, xf, -1)
	_prop_collision(out, w.kind, xf, float(w.scale))


# What stands in one wild cell (WILD_CELL metres square), if anything: {kind, pos, yaw, scale}, or {}. Everything here is a pure function of the
# cell and the plan, so tools and games can ask where the rocks, logs and stumps are without building a chunk.
func wild_prop_in_cell(cx: int, cz: int) -> Dictionary:
	var mx := (cx + 0.5) * WILD_CELL
	var mz := (cz + 0.5) * WILD_CELL
	if absf(mx) > WorldPlan.HALF - 4.0 or absf(mz) > WorldPlan.HALF - 4.0:
		return {}
	var roll := Geo.hash01(cx, cz, 201)
	if roll > 0.06:
		return {}
	var x := (cx + 0.15 + 0.7 * Geo.hash01(cx, cz, 203)) * WILD_CELL
	var z := (cz + 0.15 + 0.7 * Geo.hash01(cx, cz, 205)) * WILD_CELL
	if plan.occ.has(x, z, OccGrid.ROAD | OccGrid.BUILDING | OccGrid.LOT | OccGrid.WATER | OccGrid.PAVED | OccGrid.CLEAR):
		return {}
	if _underwater(x, z, plan.terrain.height(x, z)):
		return {}
	var forest := plan.forest_at(x, z)
	var slope := plan.terrain.slope(x, z, 3.0)
	var kind := ""
	var scale := 1.0
	var pick := roll / 0.06
	if pick < 0.12 + minf(slope * 1.2, 0.3) + (0.1 if plan.creek_distance(Vector2(x, z)) < 14.0 else 0.0):
		var r := Geo.hash01(cx, cz, 207)
		kind = "rock_a" if r < 0.45 else ("rock_b" if r < 0.8 else "rock_c")
		scale = 0.7 + 0.8 * Geo.hash01(cx, cz, 209)
	elif forest > 0.3 and pick < 0.62:
		kind = "log"
		scale = 0.8 + 0.4 * Geo.hash01(cx, cz, 209)
	elif forest > 0.3 and pick < 0.9:
		kind = "stump"
		scale = 0.8 + 0.5 * Geo.hash01(cx, cz, 209)
	else:
		return {}
	return {"kind": kind, "pos": Vector3(x, plan.terrain.height(x, z), z), "yaw": Geo.hash01(cx, cz, 211) * TAU, "scale": scale}


# Every wild rock, log and stump whose cell lies in a rectangle of the world (metres).
func wild_props_in(rect: Rect2) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for cz in range(int(floor(rect.position.y / WILD_CELL)), int(ceil(rect.end.y / WILD_CELL))):
		for cx in range(int(floor(rect.position.x / WILD_CELL)), int(ceil(rect.end.x / WILD_CELL))):
			var w := wild_prop_in_cell(cx, cz)
			if not w.is_empty():
				out.append(w)
	return out


# The near part: every wild plant built into the chunk's one foliage mesh (a whole wood is a single draw call), trunks you can bump into,
# and some tufts of long grass, thicker in the meadows.
func _wild(c: Vector2i, out: Dictionary, mm: Dictionary) -> void:
	var batch := _batch(out.arch, "foliage_tree")
	for p: Dictionary in _wild_plants(c, true):
		var xf := Transform3D(Basis(Vector3.UP, p.yaw).scaled(Vector3.ONE * float(p.scale)), p.pos)
		batch.append_mesh(TreeKit.packed[p.kind], xf, 0)
		if not p.under:
			var radius: float = float(TreeKit.info[p.kind].trunk_radius) * float(p.scale)
			if radius > 0.0:
				out.solid.append({"shape": _cylinder_shape(radius), "xf": Transform3D(Basis(), (p.pos as Vector3) + Vector3(0, 1.5, 0))})
	var cells := int(CS / WILD_CELL)
	var occ := plan.occ
	var prop_batch := _batch(out.props, "painted")
	for jz in cells:
		for jx in cells:
			var cx := c.x * cells + jx
			var cz := c.y * cells + jz
			var mx := (cx + 0.5) * WILD_CELL
			var mz := (cz + 0.5) * WILD_CELL
			_wild_prop(c, cx, cz, mx, mz, out, prop_batch)
			_add_reeds(cx, cz, mm)
			var g := plan.grass_density_at(mx, mz)
			if g < 0.05 or occ.has(mx, mz, OccGrid.ROAD | OccGrid.BUILDING | OccGrid.LOT | OccGrid.WATER | OccGrid.PAVED | OccGrid.CLEAR):
				continue
			var count := int(g * 0.7 + Geo.hash01(cx, cz, 121))
			for k in count:
				var gx := (cx + Geo.hash01(cx, cz, 123 + k * 2)) * WILD_CELL
				var gz := (cz + Geo.hash01(cx, cz, 124 + k * 2)) * WILD_CELL
				var gy := plan.terrain.height(gx, gz)
				if _underwater(gx, gz, gy):
					continue
				_add_grass(mm, Vector3(gx, gy, gz), 0.8 + 0.7 * Geo.hash01(cx, cz, 131 + k), Geo.hash01(cx, cz, 137 + k) * TAU)


# ---- props, wires, sand -----------------------------------------------------------------------------------------------------------------

# The things placed by rule in the plan (PropPlacer): merged into the chunk's "painted" mesh, each with the collision it should have.
func _props_near(out: Dictionary, items: Dictionary) -> void:
	var batch := _batch(out.props, "painted")
	var lamp_tint := TintPalette.index_of(Color(0.30, 0.31, 0.32))
	var head_tint := TintPalette.index_of(Color(0.9, 0.85, 0.7))
	for i: int in items.props:
		var pr: Dictionary = plan.props[i]
		var pos: Vector3 = pr.p
		var yaw: float = pr.y
		if pr.k == "lamp":
			_lamp(out, batch, Vector2(pos.x, pos.z), pos.y, Vector2(sin(yaw), cos(yaw)), lamp_tint, head_tint)
			continue
		var xf := Transform3D(Basis(Vector3.UP, yaw), pos)
		PropKit.add(batch, pr.k, xf, pr.t)
		_prop_collision(out, pr.k, xf, 1.0)


# The tall landmarks (water towers, silos) are part of the far-away version of the chunk too.
func _props_far(out: Dictionary, items: Dictionary) -> void:
	for i: int in items.props:
		var pr: Dictionary = plan.props[i]
		if pr.far:
			PropKit.add(out.far_arch, pr.k, Transform3D(Basis(Vector3.UP, float(pr.y)), pr.p), pr.t)


func _prop_collision(out: Dictionary, kind: String, xf: Transform3D, scale: float) -> void:
	var e: Dictionary = PropKit.info.get(kind, {})
	match e.get("solid", "none"):
		"box":
			var b: Variant = PropKit.box_of(kind)
			if b != null:
				var size: Vector3 = (b as Array)[1]
				var centre: Vector3 = (b as Array)[0]
				out.solid.append({"shape": _box_shape(size * scale), "xf": xf * Transform3D(Basis(), centre * scale)})
		"cyl":
			var h: float = float(e.height) * scale
			out.solid.append({"shape": _cylinder_shape_hr(float(e.radius) * scale, h), "xf": Transform3D(Basis(), xf.origin + Vector3(0.0, h * 0.5, 0.0))})


# Overhead wires: thin crossed ribbons, so they show from every side with no transparency.
func _wires(out: Dictionary, items: Dictionary) -> void:
	var batch := _batch(out.props, "painted")
	var tint := TintPalette.index_of(PropKit.COLOURS["p_dark"])
	for i: int in items.wires:
		var pts: PackedVector3Array = plan.wires[i].pts
		for k in pts.size() - 1:
			var a := pts[k]
			var b := pts[k + 1]
			var dir := (b - a).normalized()
			var side := dir.cross(Vector3.UP).normalized() * 0.025
			var up := Vector3.UP * 0.025
			for ribbon: Array in [[side, Vector3.UP], [up, side.normalized()]]:
				var off: Vector3 = ribbon[0]
				var n: Vector3 = ribbon[1]
				var corners := [a - off, a + off, b + off, b - off]
				batch.add_quad(corners, n, [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)], Color.WHITE, tint)
				batch.add_quad([corners[3], corners[2], corners[1], corners[0]], -n, [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)], Color.WHITE, tint)


# Sand under the playgrounds: a disc following the ground.
func _sites(out: Dictionary, items: Dictionary) -> void:
	for sid: int in items.sites:
		var site: Dictionary = plan.sites[sid]
		if site.kind != "sand":
			continue
		var centre: Vector2 = site.pos
		var radius: float = site.radius
		var batch := _batch(out.ground, "sand")
		var rings := 3
		var segments := 24
		var base := batch.vertex_count()
		var cy := plan.terrain.height(centre.x, centre.y) + 0.03
		batch.vertex(Vector3(centre.x, cy, centre.y), Vector3.UP, centre, Color.WHITE)
		for ring in range(1, rings + 1):
			var rr := radius * float(ring) / rings
			for k in segments:
				var q := centre + Vector2.from_angle(TAU * k / segments) * rr
				batch.vertex(Vector3(q.x, plan.terrain.height(q.x, q.y) + 0.03, q.y), Vector3.UP, q, Color.WHITE)
		for k in segments:
			var k2 := (k + 1) % segments
			batch.tri_facing(base, base + 1 + k, base + 1 + k2, Vector3.UP)
			for ring in range(1, rings):
				var a := base + 1 + (ring - 1) * segments
				var b := base + 1 + ring * segments
				batch.tri_facing(a + k, b + k, b + k2, Vector3.UP)
				batch.tri_facing(a + k, b + k2, a + k2, Vector3.UP)


# One tree. Far: a stand-in scaled to the tree's size. Near: an instance of its model, plus a trunk to bump into.
func _add_tree(out: Dictionary, mm: Dictionary, kind: String, pos: Vector3, yaw: float, scale: float, far: bool) -> void:
	var info: Dictionary = TreeKit.info.get(kind, {})
	if far:
		var crown: float = float(info.get("crown_radius", 3.0)) * scale
		var height: float = float(info.get("height", 6.0)) * scale
		var list_key := "__far_cone__" if info.get("kind", "") == "conifer" else "__far__"
		(mm[list_key] as Array).append(Transform3D(Basis.from_scale(Vector3(crown, height, crown)), pos))
		return
	if not mm.has(kind):
		mm[kind] = []
	(mm[kind] as Array).append(Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * scale), pos))
	var radius: float = float(info.get("trunk_radius", 0.0)) * scale
	if radius > 0.0:
		out.solid.append({"shape": _cylinder_shape(radius), "xf": Transform3D(Basis(), pos + Vector3(0, 1.5, 0))})


# Tall tufts standing in the shallows at the edge of a lake or pond (the ordinary grass tuft, grown big), a few tries per 4 m cell.
func _add_reeds(cx: int, cz: int, mm: Dictionary) -> void:
	var w := plan.water_at((cx + 0.5) * WILD_CELL, (cz + 0.5) * WILD_CELL)
	if w.is_empty():
		return
	var level: float = w.level
	for k in 5:
		var x := (cx + Geo.hash01(cx, cz, 301 + k * 2)) * WILD_CELL
		var z := (cz + Geo.hash01(cx, cz, 302 + k * 2)) * WILD_CELL
		var y := plan.terrain.height(x, z)
		if y > level - 0.3 and y < level + 0.45 and plan.water_at(x, z) == w:
			_add_grass(mm, Vector3(x, y, z), 1.5 + 1.0 * Geo.hash01(cx, cz, 311 + k), Geo.hash01(cx, cz, 317 + k) * TAU)


func _add_grass(mm: Dictionary, pos: Vector3, scale: float, yaw: float) -> void:
	if not mm.has("grass"):
		mm["grass"] = []
	(mm["grass"] as Array).append(Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * scale), pos))


static func _pack_transforms(list: Array) -> PackedFloat32Array:
	var buf := PackedFloat32Array()
	buf.resize(list.size() * 12)
	for i in list.size():
		var t: Transform3D = list[i]
		var o := i * 12
		buf[o] = t.basis.x.x
		buf[o + 1] = t.basis.y.x
		buf[o + 2] = t.basis.z.x
		buf[o + 3] = t.origin.x
		buf[o + 4] = t.basis.x.y
		buf[o + 5] = t.basis.y.y
		buf[o + 6] = t.basis.z.y
		buf[o + 7] = t.origin.y
		buf[o + 8] = t.basis.x.z
		buf[o + 9] = t.basis.y.z
		buf[o + 10] = t.basis.z.z
		buf[o + 11] = t.origin.z
	return buf


func _finish_mms(mm: Dictionary, out: Dictionary) -> void:
	for name: String in mm:
		var list: Array = mm[name]
		out.mms.append({"name": name, "buffer": _pack_transforms(list), "count": list.size(), "grass": name == "grass"})


# ---- shared collision shapes ---------------------------------------------------------------------------------------------------------

func _box_shape(size: Vector3) -> BoxShape3D:
	var key := "b%.2f,%.2f,%.2f" % [size.x, size.y, size.z]
	if not _shapes.has(key):
		var s := BoxShape3D.new()
		s.size = size
		_shapes[key] = s
	return _shapes[key]


func _cylinder_shape_hr(radius: float, height: float) -> CylinderShape3D:
	var r := snappedf(radius, 0.04)
	var key := "c%.2f/%.1f" % [r, snappedf(height, 0.2)]
	if not _shapes.has(key):
		var sh := CylinderShape3D.new()
		sh.radius = r
		sh.height = maxf(height, 0.1)
		_shapes[key] = sh
	return _shapes[key]


func _cylinder_shape(radius: float) -> CylinderShape3D:
	var r := snappedf(radius, 0.04)
	var key := "c%.2f" % r
	if not _shapes.has(key):
		var s := CylinderShape3D.new()
		s.radius = r
		s.height = 3.0
		_shapes[key] = s
	return _shapes[key]
