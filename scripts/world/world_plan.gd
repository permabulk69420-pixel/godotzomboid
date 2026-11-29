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
var sites: Array = []               # special places with their own props (parks, parking lots, plazas...)
var districts: Array = []           # {id, kind, poly, wild, trees, ...}
var chunk_items: Dictionary = {}    # Vector2i -> {road_ranges, nodes, lots, sites}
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
	_index_chunks()
	stats = {"ms": Time.get_ticks_msec() - t0, "roads": net.roads.size(), "nodes": net.nodes.size(), "lots": lots.size(),
		"buildings": lots.filter(func(l): return l.building != "").size(), "rejects": debug_counts}
	return self


func count(what: String) -> void:
	debug_counts[what] = debug_counts.get(what, 0) + 1


func add_lot(lot: Dictionary) -> int:
	lot["id"] = lots.size()
	lots.append(lot)
	return lot.id


func add_site(site: Dictionary) -> int:
	site["id"] = sites.size()
	sites.append(site)
	return site.id


# Roads and junctions have to be finished (net.finish) before this: it stamps their corridors into the occupancy grid and their level
# beds into the terrain.
func stamp_roads() -> void:
	for r: Dictionary in net.roads:
		var corridor: float = RoadProfiles.corridor_of(r.kind)
		var pos: PackedVector2Array = r.sec_pos
		var hs: PackedFloat32Array = r.sec_h
		for k in pos.size() - 1:
			occ.stamp_capsule(pos[k], pos[k + 1], corridor + 0.4, OccGrid.ROAD)
			terrain.add_segment(pos[k], pos[k + 1], hs[k] - BED, hs[k + 1] - BED, corridor + 0.15, 1.4, WorldTerrain.K_ROAD)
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
		terrain.add_segment(n.pos, n.pos, low - BED, low - BED, reach + 0.2, 1.4, WorldTerrain.K_ROAD)


static func chunk_of(p: Vector2) -> Vector2i:
	return Vector2i(floori(p.x / CHUNK), floori(p.y / CHUNK))


func _slot(c: Vector2i) -> Dictionary:
	if not chunk_items.has(c):
		chunk_items[c] = {"road_ranges": [], "nodes": [], "lots": [], "sites": []}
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
