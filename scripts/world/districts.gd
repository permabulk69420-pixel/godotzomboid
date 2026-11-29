# The map: which district goes where, and the generators that fill each one with roads, lots and buildings. Roads first (all of them,
# then the network is finished so every junction is shaped), then lots along them, then special sites.
class_name Districts
extends RefCounted

const ARTERIAL_Z_RIDGE := -165.0
const ARTERIAL_Z_MILL := 215.0


static func build_all(plan: WorldPlan) -> void:
	_macro_terrain(plan)
	_arterials(plan)
	_old_suburb_roads(plan)
	plan.net.finish(func(p: Vector2) -> float: return plan.terrain.base_height(p.x, p.y))
	plan.stamp_roads()
	_old_suburb_lots(plan)


# ---- the land -------------------------------------------------------------------------------------------------------------------------

static func _macro_terrain(plan: WorldPlan) -> void:
	var t := plan.terrain
	t.add_blob(Vector2(-400, -380), 330.0, 26.0)       # the north-west ridge
	t.add_blob(Vector2(-80, -430), 170.0, 14.0)        # the hill with the church
	t.add_blob(Vector2(560, 40), 300.0, 14.0)          # rising ground in the east
	# built-up land is calm, the rest rolls
	for iz in t.grid_n:
		for ix in t.grid_n:
			var c := Vector2((ix + 0.5) * WorldTerrain.GRID_CELL - t.half, (iz + 0.5) * WorldTerrain.GRID_CELL - t.half)
			t.wild_grid[iz * t.grid_n + ix] = 0.2 if Rect2(-330, -190, 480, 420).has_point(c) else 0.8


# ---- arterials ---------------------------------------------------------------------------------------------------------------------------

static func _arterials(plan: WorldPlan) -> void:
	var net := plan.net
	net.add_road("arterial", PackedVector2Array([Vector2(-600, -172), Vector2(-450, -168), Vector2(-300, -166), Vector2(-160, -164), Vector2(-20, -165),
		Vector2(120, -166), Vector2(250, -158), Vector2(400, -172), Vector2(600, -184)]), -1, -1, {"name": "Ridge Road"})
	net.add_road("arterial", PackedVector2Array([Vector2(-600, 232), Vector2(-450, 226), Vector2(-300, 219), Vector2(-160, 215), Vector2(-20, 214),
		Vector2(120, 215), Vector2(250, 208), Vector2(400, 202), Vector2(600, 196)]), -1, -1, {"name": "Mill Road"})


# ---- the old suburb: a gently warped grid of streets with alleys behind the houses --------------------------------------------------------

const OLD_XS := [-300.0, -160.0, -20.0, 120.0]
const OLD_ROWS := [{"name": "Oak Street", "z": -84.0}, {"name": "Maple Street", "z": 0.0}, {"name": "Elm Street", "z": 84.0}, {"name": "Pine Street", "z": 150.0}]


static func _old_suburb_roads(plan: WorldPlan) -> void:
	var net := plan.net
	var rng := plan.rng
	# lattice nodes: rows (streets running west-east) x columns (running north-south)
	var cols := OLD_XS.size()
	var grid := []                                    # grid[col][row] -> node id; row -1 / last = the arterials
	for c in cols:
		grid.append([])
	for c in cols:
		var x: float = OLD_XS[c]
		var ridge := net.node_at_or_split(Vector2(x, ARTERIAL_Z_RIDGE), 14.0)
		grid[c].append(ridge)
		for row: Dictionary in OLD_ROWS:
			var jitter := Vector2(rng.randf_range(-2.5, 2.5), rng.randf_range(-2.0, 2.0))
			if row.name == "Maple Street":
				jitter = Vector2(0.0, 0.0)
			grid[c].append(net.add_node(Vector2(x, float(row.z)) + jitter))
		var mill := net.node_at_or_split(Vector2(x, ARTERIAL_Z_MILL), 14.0)
		grid[c].append(mill)
	# streets west-east
	for j in OLD_ROWS.size():
		for c in cols - 1:
			_link(net, rng, "local", grid[c][j + 1], grid[c + 1][j + 1], 3.0 if OLD_ROWS[j].name != "Maple Street" else 0.0, OLD_ROWS[j].name)
	# streets north-south (Park Avenue, the last one, is a collector)
	for c in cols:
		var kind := "collector" if c == cols - 1 else "local"
		for j in grid[c].size() - 1:
			_link(net, rng, kind, grid[c][j], grid[c][j + 1], 3.0, "")
	# alleys through the blocks between Oak, Maple and Elm
	for c in cols - 1:
		for z in [-42.0, 42.0]:
			var a := net.node_at_or_split(Vector2(OLD_XS[c], z), 14.0)
			var b := net.node_at_or_split(Vector2(OLD_XS[c + 1], z), 14.0)
			if a >= 0 and b >= 0 and a != b:
				_link(net, rng, "alley", a, b, 1.5, "alley")


# A road between two nodes, leaving each at right angles to where it is going, bending a little in the middle.
static func _link(net: RoadNet, rng: RandomNumberGenerator, kind: String, a: int, b: int, bend: float, name: String) -> int:
	var pa: Vector2 = net.nodes[a].pos
	var pb: Vector2 = net.nodes[b].pos
	var dir := (pb - pa).normalized()
	var length := pa.distance_to(pb)
	var stub := minf(20.0, length * 0.25)
	var mid := (pa + pb) * 0.5 + Geo.left_of(dir) * rng.randf_range(-bend, bend)
	var ctrl := PackedVector2Array([pa, pa + dir * stub, mid, pb - dir * stub, pb])
	return net.add_road(kind, ctrl, a, b, {"name": name})


static func _old_suburb_lots(plan: WorldPlan) -> void:
	var prm := {
		"types": [["house_0", 1.0], ["house_1", 1.0], ["house_2", 1.0], ["house_3", 1.0], ["house_4", 1.0], ["house_5", 1.0], ["house_6", 1.0], ["house_7", 1.0], ["twostorey_a", 2.0]],
		"lot_w": Vector2(17.0, 26.0), "setback": Vector2(7.0, 9.5), "max_depth": 34.0, "gap": 0.04, "district": 0,
		"wild": Vector3(0.35, 0.45, 0.2),
	}
	for r: Dictionary in plan.net.roads:
		if r.kind == "local" or r.kind == "collector":
			for side in [1, -1]:
				LotPlacer.place_row(plan, r.id, side, prm)
