# The whole world as plain data, generated from a seed: the terrain's shape, the road network, every lot and building, the sites, and an
# index saying which chunk each piece belongs to. Nothing here creates a node or touches the rendering server, so it can be built on a
# worker thread while the game shows its loading view, and read by any number of chunk-builder threads afterwards.
#
# The same seed always gives the same world. Hand edits are meant to go in a separate layer on top of this data.
class_name WorldPlan
extends RefCounted

const CHUNK := 64.0
const HALF := 640.0
const CHUNKS := 20                  # chunks per side
const BED := 0.10                   # ground under a road sits this far below its surface

var seed_value := 1
var rng := RandomNumberGenerator.new()
var terrain: WorldTerrain
var net := RoadNet.new()
var occ: OccGrid
var lots: Array = []                # buildings and empty plots, see LotPlacer
var sites: Array = []               # special places (playground sand, plazas ...): {kind, pos, ...}, drawn by the chunk builder
var props: Array = []               # everything small that is placed by rule: {k: kind, p: Vector3, y: yaw, t: main paint (palette index or -1), far: bool}
var wires: Array = []               # overhead wires: {pts: PackedVector3Array}
var keepouts: Array = []            # {p: Vector2, r: float}: driveways and the like, which props keep clear of
var districts: Array = []           # {id, kind, poly, wild, trees, ...}
var chunk_items: Dictionary = {}    # Vector2i -> {road_ranges, nodes, lots, sites, water, bridges}
var creek: Dictionary = {}          # {pts, cum, level, half}: Mill Creek's centre line, the water level at each point, half the water's width
var lake: Dictionary = {}           # {c, r, level}
var bridges: Array = []             # {road, k0, k1}: runs of road cross-sections that span the creek
# what grows where, one value per 32 m cell: how likely a tree is per 5 m cell (0..1), which species mix, how much long grass
var tree_grid := PackedFloat32Array()
var mix_grid := PackedByteArray()
var grass_grid := PackedFloat32Array()
var cover_n := 0
var creek_near := PackedByteArray()   # 1 for 32 m cells near the creek (see index_creek)
var stats := {}
var debug_counts := {}


func generate(world_seed: int = 1) -> WorldPlan:
	var t0 := Time.get_ticks_msec()
	seed_value = world_seed
	rng.seed = world_seed
	terrain = WorldTerrain.new(world_seed, HALF)
	occ = OccGrid.new(HALF)
	BuildingCatalog.load_all()
	Districts.build_all(self)
	terrain.build_index()
	PropPlacer.place_all(self)
	_index_chunks()
	stats = {"ms": Time.get_ticks_msec() - t0, "roads": net.roads.size(), "nodes": net.nodes.size(), "lots": lots.size(),
		"buildings": lots.filter(func(l): return l.building != "").size(), "rejects": debug_counts}
	return self


# Which 32 m cells lie within about 60 m of the creek, so that the (many) questions about points far from it are answered without
# walking its whole centre line. Call once the creek is set.
func index_creek() -> void:
	creek_near = PackedByteArray()
	if creek.is_empty():
		return
	var n := int(ceil(HALF * 2.0 / WorldTerrain.GRID_CELL))
	creek_near.resize(n * n)
	creek_near.fill(0)
	var pts: PackedVector2Array = creek.pts
	for p in pts:
		var cx := clampi(int(floor((p.x + HALF) / WorldTerrain.GRID_CELL)), 0, n - 1)
		var cz := clampi(int(floor((p.y + HALF) / WorldTerrain.GRID_CELL)), 0, n - 1)
		for dz in range(-2, 3):
			for dx in range(-2, 3):
				var ix := cx + dx
				var iz := cz + dz
				if ix >= 0 and ix < n and iz >= 0 and iz < n:
					creek_near[iz * n + ix] = 1


func _near_creek(p: Vector2) -> bool:
	if creek_near.is_empty():
		return not creek.is_empty()
	var n := int(ceil(HALF * 2.0 / WorldTerrain.GRID_CELL))
	var cx := clampi(int(floor((p.x + HALF) / WorldTerrain.GRID_CELL)), 0, n - 1)
	var cz := clampi(int(floor((p.y + HALF) / WorldTerrain.GRID_CELL)), 0, n - 1)
	return creek_near[cz * n + cx] != 0


# Distance from p to the creek's centre line (INF if there is no creek or p is far from it).
func creek_distance(p: Vector2) -> float:
	if creek.is_empty() or not _near_creek(p):
		return INF
	return Geo.closest_on_polyline(creek.pts, creek.cum, p).dist


# The lowest a road may run at p: clear of the water where it crosses the creek (-INF elsewhere).
func road_floor(p: Vector2) -> float:
	if creek.is_empty() or not _near_creek(p):
		return -INF
	var hit := Geo.closest_on_polyline(creek.pts, creek.cum, p)
	if hit.dist > float(creek.half) + 14.0:
		return -INF
	var level: float = _creek_level_at(hit.s)
	return level + 1.05 * (1.0 - Geo.smoothstep01((hit.dist - float(creek.half) - 3.0) / 11.0))


func _creek_level_at(s: float) -> float:
	var i := Geo.segment_index(creek.cum, s)
	var cum: PackedFloat32Array = creek.cum
	var seg := cum[i + 1] - cum[i]
	return lerpf(creek.level[i], creek.level[i + 1], (s - cum[i]) / seg if seg > 1e-6 else 0.0)


func _cover_cell(x: float, z: float) -> int:
	var cell := WorldTerrain.GRID_CELL
	return clampi(int(floor((z + HALF) / cell)), 0, cover_n - 1) * cover_n + clampi(int(floor((x + HALF) / cell)), 0, cover_n - 1)


func _cover_bilinear(grid: PackedFloat32Array, x: float, z: float) -> float:
	var cell := WorldTerrain.GRID_CELL
	var gx := (x + HALF) / cell - 0.5
	var gz := (z + HALF) / cell - 0.5
	var ix := clampi(int(floor(gx)), 0, cover_n - 2)
	var iz := clampi(int(floor(gz)), 0, cover_n - 2)
	var fx := clampf(gx - ix, 0.0, 1.0)
	var fz := clampf(gz - iz, 0.0, 1.0)
	var a := grid[iz * cover_n + ix]
	var b := grid[iz * cover_n + ix + 1]
	var c := grid[(iz + 1) * cover_n + ix]
	var d := grid[(iz + 1) * cover_n + ix + 1]
	return lerpf(lerpf(a, b, fx), lerpf(c, d, fx), fz)


func tree_density_at(x: float, z: float) -> float:
	return _cover_bilinear(tree_grid, x, z)


func grass_density_at(x: float, z: float) -> float:
	return _cover_bilinear(grass_grid, x, z)


# The farmland south-west of the town is a patchwork of fields (80 x 120 m): meadow, wheat, green crops, ploughed earth, fallow, each with
# stripes (rows) running one way or the other. Returns {tint: the colour the lawn is multiplied by, earth: how much forest-floor texture shows
# through}. Only vertex colours: no geometry, no draw calls.
const FARM_RECT := Rect2(-640.0, 225.0, 560.0, 330.0)
const FIELD_W := 80.0
const FIELD_H := 120.0


func field_at(x: float, z: float) -> Dictionary:
	if not FARM_RECT.has_point(Vector2(x, z)):
		return {"tint": Color.WHITE, "earth": 0.0}
	var fx := int(floor((x - FARM_RECT.position.x) / FIELD_W))
	var fz := int(floor((z - FARM_RECT.position.y) / FIELD_H))
	var kind := int(Geo.hash01(fx, fz, 901) * 5.0)
	var along_x := Geo.hash01(fx, fz, 903) < 0.5
	var row := fposmod((z if along_x else x) / 7.0, 2.0) < 1.0
	# soften the edge of each field into the next
	var ex := minf(fposmod(x - FARM_RECT.position.x, FIELD_W), FIELD_W - fposmod(x - FARM_RECT.position.x, FIELD_W))
	var ez := minf(fposmod(z - FARM_RECT.position.y, FIELD_H), FIELD_H - fposmod(z - FARM_RECT.position.y, FIELD_H))
	var inside := clampf(minf(ex, ez) / 5.0, 0.0, 1.0)
	var tint := Color.WHITE
	var earth := 0.0
	match kind:
		1:      # wheat
			tint = Color(1.30, 1.12, 0.62) if row else Color(1.16, 1.0, 0.52)
		2:      # green crops
			tint = Color(0.78, 1.05, 0.62) if row else Color(0.68, 0.94, 0.54)
		3:      # ploughed
			tint = Color(0.82, 0.60, 0.44) if row else Color(0.64, 0.46, 0.34)
			earth = 0.8
		4:      # fallow
			tint = Color(1.1, 1.0, 0.72) if row else Color(1.0, 0.92, 0.66)
	return {"tint": Color.WHITE.lerp(tint, inside), "earth": earth * inside}


# 0 in the open .. 1 deep in the woods: the ground there is darker and greener (shade, leaf litter).
func forest_at(x: float, z: float) -> float:
	return clampf(_cover_bilinear(tree_grid, x, z) * 2.2, 0.0, 1.0)


func tree_mix_at(x: float, z: float) -> int:
	return mix_grid[_cover_cell(x, z)]


func count(what: String) -> void:
	debug_counts[what] = debug_counts.get(what, 0) + 1


func add_lot(lot: Dictionary) -> int:
	lot["id"] = lots.size()
	lots.append(lot)
	return lot.id


func add_prop(kind: String, pos: Vector3, yaw: float, tint: int = -1, far: bool = false) -> int:
	props.append({"k": kind, "p": pos, "y": yaw, "t": tint, "far": far})
	return props.size() - 1


func add_site(site: Dictionary) -> int:
	site["id"] = sites.size()
	sites.append(site)
	return site.id


# Roads and junctions have to be finished (net.finish) before this: it stamps their corridors into the occupancy grid and their level
# beds into the terrain.
func stamp_roads() -> void:
	bridges.clear()
	for r: Dictionary in net.roads:
		var corridor: float = RoadProfiles.corridor_of(r.kind)
		var pos: PackedVector2Array = r.sec_pos
		var hs: PackedFloat32Array = r.sec_h
		var run_start := -1
		for k in pos.size() - 1:
			occ.stamp_capsule(pos[k], pos[k + 1], corridor + 0.4, OccGrid.ROAD)
			var over_water: bool = not creek.is_empty() and creek_distance((pos[k] + pos[k + 1]) * 0.5) < float(creek.half) + 3.5 and r.kind != "path"
			if over_water:
				if run_start < 0:
					run_start = k
				continue                                   # a bridge: the ground beneath keeps its creek bed
			if run_start >= 0:
				bridges.append({"road": r.id, "k0": run_start, "k1": k})
				run_start = -1
			terrain.add_segment(pos[k], pos[k + 1], hs[k] - BED, hs[k + 1] - BED, corridor + 0.15, 1.4, WorldTerrain.K_ROAD)
		if run_start >= 0:
			bridges.append({"road": r.id, "k0": run_start, "k1": pos.size() - 1})
	for n: Dictionary in net.nodes:
		var poly: PackedVector2Array = n.poly
		if poly.size() < 3:
			continue
		var reach := 0.0
		var low := 1e9
		for i in poly.size():
			reach = maxf(reach, (n.pos as Vector2).distance_to(poly[i]))
			low = minf(low, n.poly_h[i])
		var extra: float = RoadProfiles.corridor_of(n.poly_kind) - RoadProfiles.half_of(n.poly_kind) + 0.4
		occ.stamp_disc(n.pos, reach + extra, OccGrid.ROAD)
		# the ground under a junction follows its surface: a ray from the centre to every point of the outline, and the bands round the outside
		var npos: Vector2 = n.pos
		for i in poly.size():
			terrain.add_segment(npos, poly[i], float(n.h) - BED, float(n.poly_h[i]) - BED, 1.7, 1.4, WorldTerrain.K_ROAD)
		for o: Dictionary in n.outlines:
			var opts: PackedVector2Array = o.pts
			var band := maxf(RoadProfiles.corridor_of(o.kind_a) - RoadProfiles.half_of(o.kind_a), RoadProfiles.corridor_of(o.kind_b) - RoadProfiles.half_of(o.kind_b)) + 0.15
			for j in opts.size() - 1:
				terrain.add_segment(opts[j], opts[j + 1], float(o.h[j]) - BED, float(o.h[j + 1]) - BED, band, 1.4, WorldTerrain.K_ROAD)


# Water: the creek's channel is cut into the terrain and its surface recorded; the lake is a basin with a water level.
func stamp_water() -> void:
	if not creek.is_empty():
		var pts: PackedVector2Array = creek.pts
		for k in pts.size() - 1:
			terrain.add_segment(pts[k], pts[k + 1], creek.level[k] - 0.9, creek.level[k + 1] - 0.9, 1.5, 5.0, WorldTerrain.K_CHANNEL)
			occ.stamp_capsule(pts[k], pts[k + 1], float(creek.half) + 3.0, OccGrid.WATER)
	if not lake.is_empty():
		# everything that is under the lake, and a strip of shore: the lake's footprint is a basin, not a disc
		var c: Vector2 = lake.c
		var reach := float(lake.r) + 14.0
		var level: float = lake.level
		for iz in range(int(floor((c.y - reach + occ.half) / OccGrid.CELL)), int(floor((c.y + reach + occ.half) / OccGrid.CELL)) + 1):
			for ix in range(int(floor((c.x - reach + occ.half) / OccGrid.CELL)), int(floor((c.x + reach + occ.half) / OccGrid.CELL)) + 1):
				if ix < 0 or iz < 0 or ix >= occ.n or iz >= occ.n:
					continue
				var x := (ix + 0.5) * OccGrid.CELL - occ.half
				var z := (iz + 0.5) * OccGrid.CELL - occ.half
				if Vector2(x, z).distance_to(c) <= reach and terrain.base_height(x, z) < level + 0.9:
					occ.data[iz * occ.n + ix] |= OccGrid.WATER


static func chunk_of(p: Vector2) -> Vector2i:
	return Vector2i(floori(p.x / CHUNK), floori(p.y / CHUNK))


func _slot(c: Vector2i) -> Dictionary:
	if not chunk_items.has(c):
		chunk_items[c] = {"road_ranges": [], "nodes": [], "lots": [], "sites": [], "water": [], "bridges": [], "props": [], "wires": []}
	return chunk_items[c]


func _index_chunks() -> void:
	chunk_items.clear()
	for r: Dictionary in net.roads:
		var pos: PackedVector2Array = r.sec_pos
		if pos.size() < 2:
			continue
		var run_chunk := Vector2i(1 << 20, 0)
		var run_start := 0
		for k in pos.size() - 1:
			var c := chunk_of((pos[k] + pos[k + 1]) * 0.5)
			if c != run_chunk:
				if run_chunk.x != (1 << 20):
					_slot(run_chunk).road_ranges.append([r.id, run_start, k])
				run_chunk = c
				run_start = k
		_slot(run_chunk).road_ranges.append([r.id, run_start, pos.size() - 1])
	for n: Dictionary in net.nodes:
		_slot(chunk_of(n.pos)).nodes.append(n.id)
	for l: Dictionary in lots:
		_slot(chunk_of(l.origin if l.building != "" else l.centre)).lots.append(l.id)
	for s: Dictionary in sites:
		_slot(chunk_of(s.pos)).sites.append(s.id)
	for i in props.size():
		var pp: Vector3 = props[i].p
		_slot(chunk_of(Vector2(pp.x, pp.z))).props.append(i)
	for i in wires.size():
		var wp: PackedVector3Array = wires[i].pts
		_slot(chunk_of(Vector2(wp[0].x, wp[0].z))).wires.append(i)
	# the creek's strips, by the chunk each starts in; bridges by the chunk of their middle
	if not creek.is_empty():
		var cp: PackedVector2Array = creek.pts
		for k in cp.size() - 1:
			_slot(chunk_of((cp[k] + cp[k + 1]) * 0.5)).water.append(k)
	for i in bridges.size():
		var br: Dictionary = bridges[i]
		var r: Dictionary = net.roads[br.road]
		_slot(chunk_of((r.sec_pos[br.k0] + r.sec_pos[br.k1]) * 0.5)).bridges.append(i)
