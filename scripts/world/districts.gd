# The map: where the hills, the lake and the creek are, which district goes where, and the generators that fill each one with roads, lots
# and buildings. Roads first (every road, then the network is finished so every junction is shaped), then lots along them, then sites.
#
#   north-west: a curving suburb of cul-de-sacs, and estates up the ridge        north: the church on its hill, with the water tower
#   centre-west: the old suburb, a warped grid with alleys (Maple Street is the original street)
#   centre: Mill Creek (north-east lake to south-west) with a long park along it and bridges at Ridge Road, Main Street, Mill Road
#   centre-east: Main Street downtown, apartments on Linden Avenue, a commercial strip on East Road
#   south-east: the industrial district            south-west: farmland and lanes           all round: woodland and hills
class_name Districts
extends RefCounted

const RIDGE_Z := -166.0
const MILL_Z := 215.0
const LAKE_C := Vector2(400, -410)
const LAKE_R := 200.0

# the wildness of the land (rolling ground vs calm): each rectangle sets the cells it covers; later ones win
const WILD_RECTS := [
	[Rect2(-330, -190, 480, 420), 0.18],          # the old suburb
	[Rect2(-570, -430, 300, 270), 0.22],          # cul-de-sac suburb
	[Rect2(-560, -640, 330, 230), 0.5],           # estates on the ridge
	[Rect2(-180, -470, 200, 300), 0.45],          # church hill
	[Rect2(130, -150, 120, 380), 0.35],           # the park
	[Rect2(250, -120, 220, 170), 0.14],           # downtown
	[Rect2(270, 40, 200, 170), 0.18],             # apartments
	[Rect2(452, -190, 190, 410), 0.2],            # the strip
	[Rect2(260, 215, 380, 330), 0.18],            # industrial
	[Rect2(-600, 225, 520, 330), 0.55],           # farmland
	[Rect2(280, -640, 360, 460), 0.7],            # lake country
]


# What grows where: [rectangle, tree chance per 5 m cell, species mix, long-grass density]. Later entries win. Mixes: 1 broadleaf woods,
# 2 conifer forest, 3 mixed woodland, 4 scattered meadow trees. The built-up districts have no wild trees (their lots plant their own).
const COVER_RECTS := [
	[Rect2(-640, -640, 1280, 1280), 0.52, 3, 0.5],                # woodland everywhere unless said otherwise
	[Rect2(-640, -640, 560, 380), 0.62, 2, 0.4],                  # conifers on the north-western hills
	[Rect2(-560, -640, 330, 230), 0.30, 3, 0.5],                  # estates: lighter woods
	[Rect2(-180, -470, 200, 300), 0.22, 4, 0.7],                  # church hill: open with trees
	[Rect2(-640, 225, 560, 330), 0.05, 4, 1.5],                   # farmland: mostly open
	[Rect2(130, -150, 120, 380), 0.14, 4, 0.9],                   # park: meadow trees
	[Rect2(-330, -190, 480, 420), 0.03, 4, 0.7],                  # old suburb: leftover corners
	[Rect2(250, -120, 220, 170), 0.0, 4, 0.3],                    # downtown
	[Rect2(270, 40, 200, 170), 0.04, 4, 0.5],                     # apartments
	[Rect2(452, -190, 190, 410), 0.04, 4, 0.5],                   # the strip
	[Rect2(260, 215, 380, 330), 0.03, 4, 0.4],                    # industrial
	[Rect2(280, -640, 360, 460), 0.42, 1, 0.5],                   # lake country: broadleaf
]


static func _cover(plan: WorldPlan) -> void:
	var n := plan.terrain.grid_n
	plan.cover_n = n
	plan.tree_grid.resize(n * n)
	plan.grass_grid.resize(n * n)
	plan.mix_grid.resize(n * n)
	for iz in n:
		for ix in n:
			var c := Vector2((ix + 0.5) * WorldTerrain.GRID_CELL - plan.terrain.half, (iz + 0.5) * WorldTerrain.GRID_CELL - plan.terrain.half)
			var tree := 0.5
			var mix := 3
			var grass := 0.5
			for e: Array in COVER_RECTS:
				if (e[0] as Rect2).has_point(c):
					tree = e[1]
					mix = e[2]
					grass = e[3]
			plan.tree_grid[iz * n + ix] = tree
			plan.mix_grid[iz * n + ix] = mix
			plan.grass_grid[iz * n + ix] = grass
	# soften the edges between neighbouring areas a little
	var soft := plan.tree_grid.duplicate()
	for iz in range(1, n - 1):
		for ix in range(1, n - 1):
			var sum := 0.0
			for dz in range(-1, 2):
				for dx in range(-1, 2):
					sum += plan.tree_grid[(iz + dz) * n + ix + dx]
			soft[iz * n + ix] = sum / 9.0
	plan.tree_grid = soft


# The named regions of the world, for `plan.district_at` and the places list: a rectangle each (the same ones the cover and wildness tables use), and
# an anchor, a spot known to be a good place to arrive. Later entries win where rectangles overlap.
const DISTRICTS := [
	{"id": "lake_country", "name": "Lake country", "rect": Rect2(280, -640, 360, 460), "anchor": Vector2(484, -290)},
	{"id": "farmland", "name": "Farmland", "rect": Rect2(-640, 225, 560, 330), "anchor": Vector2(-330, 335)},
	{"id": "estates", "name": "Ridge estates", "rect": Rect2(-560, -640, 330, 230), "anchor": Vector2(-450, -520)},
	{"id": "cul_de_sacs", "name": "Cul-de-sac suburb", "rect": Rect2(-570, -430, 300, 270), "anchor": Vector2(-400, -290)},
	{"id": "church_hill", "name": "Church hill", "rect": Rect2(-180, -470, 200, 300), "anchor": Vector2(-85, -400)},
	{"id": "old_suburb", "name": "Old suburb", "rect": Rect2(-330, -190, 480, 420), "anchor": Vector2(-160, 84)},
	{"id": "park", "name": "Mill Creek park", "rect": Rect2(130, -150, 120, 380), "anchor": Vector2(190, 0)},
	{"id": "downtown", "name": "Downtown", "rect": Rect2(250, -120, 220, 170), "anchor": Vector2(330, -20)},
	{"id": "apartments", "name": "Apartments", "rect": Rect2(270, 40, 200, 170), "anchor": Vector2(345, 130)},
	{"id": "strip", "name": "The strip", "rect": Rect2(452, -190, 190, 410), "anchor": Vector2(500, 100)},
	{"id": "industrial", "name": "Industrial yards", "rect": Rect2(260, 215, 380, 330), "anchor": Vector2(350, 330)},
]


static func build_all(plan: WorldPlan) -> void:
	plan.districts = []
	for d: Dictionary in DISTRICTS:
		plan.districts.append({"id": d.id, "name": d.name, "kind": "district", "rect": d.rect, "anchor": d.anchor})
	_macro_terrain(plan)
	_cover(plan)
	_water(plan)
	_arterials(plan)
	_old_suburb_roads(plan)
	_skeleton(plan)
	_cul_de_sacs(plan)
	_east_side(plan)
	_south_side(plan)
	_park_paths(plan)
	plan.net.finish(func(p: Vector2) -> float: return plan.terrain.base_height(p.x, p.y), func(p: Vector2) -> float: return plan.road_floor(p))
	plan.stamp_water()
	plan.stamp_roads()
	_place_lots(plan)


# ---- the land -------------------------------------------------------------------------------------------------------------------------

static func _macro_terrain(plan: WorldPlan) -> void:
	var t := plan.terrain
	t.tilt = Vector2(0.004, -0.004)                      # the whole land falls from the north-east (the lake) to the south-west
	t.add_blob(Vector2(-400, -380), 330.0, 26.0)         # the north-west ridge
	t.add_blob(Vector2(-80, -430), 170.0, 14.0)          # the hill with the church
	t.add_blob(Vector2(560, 40), 300.0, 14.0)            # rising ground in the east
	t.add_blob(Vector2(-150, 560), 230.0, 11.0)          # hills in the south
	t.add_blob(Vector2(-640, 60), 240.0, 12.0)           # and the west
	t.add_blob(LAKE_C, LAKE_R + 15.0, -8.0)              # the lake's basin
	for iz in t.grid_n:
		for ix in t.grid_n:
			var c := Vector2((ix + 0.5) * WorldTerrain.GRID_CELL - t.half, (iz + 0.5) * WorldTerrain.GRID_CELL - t.half)
			var wild := 0.88
			for entry: Array in WILD_RECTS:
				if (entry[0] as Rect2).has_point(c):
					wild = entry[1]
			t.wild_grid[iz * t.grid_n + ix] = wild


# Ponds: small basins in open ground, away from every road and lot (checked by the plan test). Each is a smooth dip in the terrain; its water stands
# just under the lowest point of its rim, and the dip is made as deep as needed that it is about `depth` metres at the middle however the ground slopes.
# `basin` is the radius of the dip; the shore comes out at about 0.6 of it.
const PONDS := [
	{"id": "park_pond", "name": "Park pond", "c": Vector2(200, -115), "basin": 20.0, "depth": 1.4},
	{"id": "farm_pond", "name": "Farm pond", "c": Vector2(-250, 430), "basin": 28.0, "depth": 1.6},
	{"id": "woods_pond", "name": "Woods pond", "c": Vector2(-450, 100), "basin": 22.0, "depth": 1.5},
	{"id": "hill_pond", "name": "Hill pond", "c": Vector2(100, -390), "basin": 24.0, "depth": 1.6},
]


static func _ponds(plan: WorldPlan) -> void:
	var t := plan.terrain
	for def: Dictionary in PONDS:
		var c: Vector2 = def.c
		var basin: float = def.basin
		var rim_min := 1e9
		for k in 16:
			var a := TAU * k / 16.0
			rim_min = minf(rim_min, t.base_height(c.x + cos(a) * basin * 0.95, c.y + sin(a) * basin * 0.95))
		var level := rim_min - 0.5
		# three overlapping dips (one at the middle and two lobes beside it) so the shore is not a circle; together they are `depth` deep at the middle
		var drop := t.base_height(c.x, c.y) - level + float(def.depth)
		var lobes := RandomNumberGenerator.new()
		lobes.seed = hash(String(def.id)) + plan.seed_value
		t.add_blob(c, basin * 0.8, -drop * 0.45)
		var angle := lobes.randf() * TAU
		for k in 2:
			var lobe_c := c + Vector2.from_angle(angle + k * PI * lobes.randf_range(0.75, 1.25)) * basin * lobes.randf_range(0.26, 0.4)
			t.add_blob(lobe_c, basin * lobes.randf_range(0.55, 0.7), -drop * 0.55)
		plan.waters.append({"id": def.id, "name": def.name, "kind": "pond", "c": c, "r": basin * 0.93, "level": level})


static func _water(plan: WorldPlan) -> void:
	var t := plan.terrain
	# the lake sits just under the lowest point of its rim
	var rim := 1e9
	for k in 16:
		var a := TAU * k / 16.0
		rim = minf(rim, t.base_height(LAKE_C.x + cos(a) * (LAKE_R + 5.0), LAKE_C.y + sin(a) * (LAKE_R + 5.0)))
	plan.lake = {"id": "lake", "name": "The lake", "kind": "lake", "c": LAKE_C, "r": LAKE_R, "level": rim - 1.0}
	plan.waters = [plan.lake]
	_ponds(plan)
	# Mill Creek leaves the lake at its south-western shore and runs south-west across the whole map
	var out_dir := (Vector2(264, -175) - LAKE_C).normalized()
	var start := LAKE_C + out_dir * LAKE_R * 0.4
	for k in 60:
		var q := LAKE_C + out_dir * (LAKE_R * 0.4 + k * 3.0)
		if t.base_height(q.x, q.y) >= float(plan.lake.level) + 0.1:
			start = q
			break
	var ctrl := PackedVector2Array([start, Vector2(330, -285), Vector2(296, -235), Vector2(264, -175), Vector2(246, -112),
		Vector2(238, -52), Vector2(244, 8), Vector2(252, 80), Vector2(246, 150), Vector2(228, 215), Vector2(190, 275), Vector2(130, 330),
		Vector2(40, 380), Vector2(-60, 430), Vector2(-160, 490), Vector2(-260, 570), Vector2(-330, 650)])
	var pts := Geo.resample(Geo.spline(ctrl, 10), 6.0)
	var raw := PackedFloat32Array()
	for p in pts:
		raw.append(t.base_height(p.x, p.y))
	var sm := raw
	for pass_i in 3:
		sm = RoadNet._smooth(sm, 5)
	var level := PackedFloat32Array()
	level.resize(pts.size())
	var cum := Geo.cumulative(pts)
	var cur: float = plan.lake.level
	for i in pts.size():
		var depth := lerpf(0.15, 0.7, Geo.smoothstep01(cum[i] / 150.0))     # the channel sinks gently into the land below the lake
		cur = minf(cur - 0.004, sm[i] - depth)                              # it never rises
		level[i] = cur
	plan.creek = {"pts": pts, "cum": cum, "level": level, "half": 4.5}
	plan.index_creek()


# ---- roads ----------------------------------------------------------------------------------------------------------------------------

static func _arterials(plan: WorldPlan) -> void:
	var net := plan.net
	net.add_road("arterial", PackedVector2Array([Vector2(-600, -172), Vector2(-450, -168), Vector2(-300, -167), Vector2(-160, -165), Vector2(-20, -166),
		Vector2(120, -167), Vector2(250, -160), Vector2(400, -173), Vector2(600, -185)]), -1, -1, {"name": "Ridge Road"})
	net.add_road("arterial", PackedVector2Array([Vector2(-600, 232), Vector2(-450, 226), Vector2(-300, 220), Vector2(-160, 216), Vector2(-20, 215),
		Vector2(120, 216), Vector2(250, 209), Vector2(400, 203), Vector2(600, 197)]), -1, -1, {"name": "Mill Road"})


# A road between two nodes, leaving each at right angles to where it is going, bending a little in the middle.
static func _link(net: RoadNet, rng: RandomNumberGenerator, kind: String, a: int, b: int, bend: float, name: String, zone: String = "") -> int:
	var pa: Vector2 = net.nodes[a].pos
	var pb: Vector2 = net.nodes[b].pos
	var dir := (pb - pa).normalized()
	var length := pa.distance_to(pb)
	var stub := minf(20.0, length * 0.25)
	var mid := (pa + pb) * 0.5 + Geo.left_of(dir) * rng.randf_range(-bend, bend)
	var ctrl := PackedVector2Array([pa, pa + dir * stub, mid, pb - dir * stub, pb])
	return net.add_road(kind, ctrl, a, b, {"name": name, "zone": zone})


# The old suburb: a gently warped grid of streets with alleys behind the houses. Maple Street runs through the middle.
const OLD_XS := [-300.0, -160.0, -20.0, 120.0]
const OLD_ROWS := [{"name": "Oak Street", "z": -84.0}, {"name": "Maple Street", "z": 0.0}, {"name": "Elm Street", "z": 84.0}, {"name": "Pine Street", "z": 150.0}]


static func _old_suburb_roads(plan: WorldPlan) -> void:
	var net := plan.net
	var rng := plan.rng
	var cols := OLD_XS.size()
	var grid := []                                    # grid[col][row] -> node id; row 0 / last = the arterials
	for c in cols:
		grid.append([])
	for c in cols:
		var x: float = OLD_XS[c]
		grid[c].append(net.node_at_or_split(Vector2(x, RIDGE_Z), 14.0))
		for row: Dictionary in OLD_ROWS:
			var jitter := Vector2(rng.randf_range(-2.5, 2.5), rng.randf_range(-2.0, 2.0))
			if row.name == "Maple Street":
				jitter = Vector2.ZERO
			grid[c].append(net.add_node(Vector2(x, float(row.z)) + jitter))
		grid[c].append(net.node_at_or_split(Vector2(x, MILL_Z), 14.0))
	for j in OLD_ROWS.size():
		for c in cols - 1:
			_link(net, rng, "local", grid[c][j + 1], grid[c + 1][j + 1], 3.0 if OLD_ROWS[j].name != "Maple Street" else 0.0, OLD_ROWS[j].name, "old")
	for c in cols:
		var kind := "collector" if c == cols - 1 else "local"
		for j in grid[c].size() - 1:
			_link(net, rng, kind, grid[c][j], grid[c][j + 1], 3.0, "Park Avenue" if c == cols - 1 else "", "old")
	for c in cols - 1:
		for z in [-42.0, 42.0]:
			var a := net.node_at_or_split(Vector2(OLD_XS[c], z), 14.0)
			var b := net.node_at_or_split(Vector2(OLD_XS[c + 1], z), 14.0)
			if a >= 0 and b >= 0 and a != b:
				_link(net, rng, "alley", a, b, 1.5, "alley")


# The collectors that tie the districts together.
static func _skeleton(plan: WorldPlan) -> void:
	var net := plan.net
	var rng := plan.rng
	# Hill Road: north from Ridge Road up to the church
	var hill := net.node_at_or_split(Vector2(-70, RIDGE_Z), 14.0)
	var hp: Vector2 = net.nodes[hill].pos
	net.add_road("collector", PackedVector2Array([hp, hp + Vector2(-1, -30), Vector2(-68, -235), Vector2(-76, -290), Vector2(-64, -340), Vector2(-82, -385), Vector2(-86, -415)]),
		hill, -1, {"name": "Hill Road", "zone": "hill", "end_style_b": "bulb", "bulb_radius": 14.0})
	# East Road: Ridge to Mill and on south into the industrial district
	var e_north := net.node_at_or_split(Vector2(452, -176), 14.0)
	var e_mid := net.node_at_or_split(Vector2(452, 200), 14.0)
	var en: Vector2 = net.nodes[e_north].pos
	var em: Vector2 = net.nodes[e_mid].pos
	net.add_road("collector", PackedVector2Array([en, en + Vector2(0, 30), Vector2(458, -90), Vector2(455, 0), Vector2(450, 100), em + Vector2(0, -30), em]),
		e_north, e_mid, {"name": "East Road", "zone": "strip"})
	net.add_road("collector", PackedVector2Array([em, em + Vector2(0, 30), Vector2(450, 300), Vector2(455, 400), Vector2(450, 480), Vector2(452, 540)]),
		e_mid, -1, {"name": "East Road", "zone": "industrial", "end_style_b": "cap"})
	# Church Street runs from Ridge Road south through downtown to Linden Avenue, School Street likewise
	var church_n := net.node_at_or_split(Vector2(300, RIDGE_Z + 3), 14.0)
	var cn: Vector2 = net.nodes[church_n].pos
	var church_s := net.add_node(Vector2(300, 70))
	net.add_road("local", PackedVector2Array([cn, cn + Vector2(0, 30), Vector2(302, -80), Vector2(300, 0), Vector2(300, 40), Vector2(300, 70)]), church_n, church_s,
		{"name": "Church Street", "zone": "downtown"})
	var school_n := net.node_at_or_split(Vector2(385, RIDGE_Z - 5), 14.0)
	var sn: Vector2 = net.nodes[school_n].pos
	var school_s := net.add_node(Vector2(385, 70))                      # on Linden Avenue's line: the two meet here
	net.add_road("local", PackedVector2Array([sn, sn + Vector2(0, 30), Vector2(383, -80), Vector2(385, 0), Vector2(385, 40), Vector2(385, 70)]), school_n, school_s,
		{"name": "School Street", "zone": "downtown"})
	# Main Street: from the Maple Street / Park Avenue crossing, over the creek, to East Road
	var park_node := net.find_node(Vector2(120, 0), 8.0)
	var m1 := net.node_at_or_split(Vector2(300, -16), 12.0)
	var m2 := net.node_at_or_split(Vector2(385, -20), 12.0)
	var m3 := net.node_at_or_split(Vector2(455, -26), 14.0)
	_link(net, rng, "main", park_node, m1, 5.0, "Main Street", "downtown")
	_link(net, rng, "main", m1, m2, 1.0, "Main Street", "downtown")
	_link(net, rng, "main", m2, m3, 1.0, "Main Street", "downtown")
	# Linden Avenue: along the apartments to East Road
	var l_end := net.node_at_or_split(Vector2(452, 70), 14.0)
	_link(net, rng, "collector", church_s, school_s, 3.0, "Linden Avenue", "apartments")
	_link(net, rng, "collector", school_s, l_end, 3.0, "Linden Avenue", "apartments")

	# Birch Drive: Ridge Road to the cul-de-sac suburb, and Summit Road up the ridge to the estates
	var birch := net.node_at_or_split(Vector2(-330, RIDGE_Z), 14.0)
	var bp: Vector2 = net.nodes[birch].pos
	var birch_end := net.add_node(Vector2(-372, -392))
	net.add_road("collector", PackedVector2Array([bp, bp + Vector2(-1, -30), Vector2(-322, -250), Vector2(-340, -300), Vector2(-362, -345), Vector2(-372, -392)]),
		birch, birch_end, {"name": "Birch Drive", "zone": "cul"})
	net.add_road("local", PackedVector2Array([Vector2(-372, -392), Vector2(-388, -420), Vector2(-425, -452), Vector2(-472, -482), Vector2(-498, -530), Vector2(-470, -578), Vector2(-414, -566)]),
		birch_end, -1, {"name": "Summit Road", "zone": "estate", "bulb_radius": 13.0})
	# Shore Road: north from Ridge Road to the cabins on the lake's east shore
	var shore := net.node_at_or_split(Vector2(452, RIDGE_Z - 8), 14.0)
	var sp: Vector2 = net.nodes[shore].pos
	var shore_ctrl := _stop_short_of_water(plan, PackedVector2Array([sp, sp + Vector2(5, -30), Vector2(472, -250), Vector2(486, -320), Vector2(470, -385)]), 30.0)
	net.add_road("local", shore_ctrl, shore, -1, {"name": "Shore Road", "zone": "lake"})


# The control points of a road cut where the ground first drops to within 2 m of the lake's surface, and `margin` metres before that (room for a
# turning circle), so that a road to the shore ends on dry land.
static func _stop_short_of_water(plan: WorldPlan, ctrl: PackedVector2Array, margin: float) -> PackedVector2Array:
	if plan.lake.is_empty():
		return ctrl
	var t := plan.terrain
	var pts := Geo.resample(Geo.spline(ctrl, 10), 4.0)
	var level: float = plan.lake.level
	var cut := pts.size()
	for i in pts.size():
		if t.base_height(pts[i].x, pts[i].y) < level + 2.2:
			cut = i
			break
	if cut >= pts.size():
		return ctrl
	var keep := maxi(4, cut - int(margin / 4.0))
	var out := PackedVector2Array()
	for i in range(0, keep, 6):
		out.append(pts[i])
	out.append(pts[keep - 1])
	return out


# Cul-de-sacs off Birch Drive, alternating sides.
static func _cul_de_sacs(plan: WorldPlan) -> void:
	var net := plan.net
	var rng := plan.rng
	var birch_id := -1
	for r: Dictionary in net.roads:
		if r.name == "Birch Drive":
			birch_id = r.id
	if birch_id < 0:
		return
	var r0: Dictionary = net.roads[birch_id]
	var length: float = r0.len
	var starts := []
	var s := 48.0
	var side := 1.0
	while s < length - 50.0:
		var p := Geo.point_at(r0.pts, r0.cum, s)
		var t := Geo.tangent_at(r0.pts, r0.cum, s, 4.0)
		starts.append({"p": p, "d": Geo.left_of(t) * side})
		s += 58.0
		side = -side
	for st: Dictionary in starts:
		var node := net.node_at_or_split(st.p, 8.0)
		var np: Vector2 = net.nodes[node].pos
		var made := false
		for dir_sign in [1.0, -1.0]:
			if made:
				break
			var d: Vector2 = (st.d as Vector2) * dir_sign
			var len_cs := rng.randf_range(72.0, 100.0)
			var bend := Geo.left_of(d) * rng.randf_range(-14.0, 14.0)
			while len_cs >= 56.0:
				var ctrl := PackedVector2Array([np, np + d * 22.0, np + d * (len_cs * 0.55) + bend * 0.5, np + d * len_cs + bend])
				if _court_ok(net, birch_id, np, ctrl):
					net.add_road("local", ctrl, node, -1, {"name": "Court", "zone": "cul"})
					made = true
					break
				len_cs -= 10.0


# Is there room for a cul-de-sac along these control points: clear of every road but its parent (30 m, and 42 m for its turning circle)?
static func _court_ok(net: RoadNet, parent: int, np: Vector2, ctrl: PackedVector2Array) -> bool:
	var pts := Geo.resample(Geo.spline(ctrl), 6.0)
	for i in pts.size():
		if pts[i].distance_to(np) < 26.0:
			continue
		var need := 30.0 if i < pts.size() - 3 else 44.0
		for r: Dictionary in net.roads:
			if r.id == parent:
				continue
			if Geo.closest_on_polyline(r.pts, r.cum, pts[i]).dist < need:
				return false
	return true


# Downtown's other streets, the strip's side road, and the apartments' court.
static func _east_side(plan: WorldPlan) -> void:
	var net := plan.net
	var rng := plan.rng
	# an apartments court off Linden Avenue, going north, and a cul-de-sac south
	var node := net.node_at_or_split(Vector2(340, 70), 12.0)           # midway between Church Street and School Street on Linden Avenue
	if node >= 0:
		var np: Vector2 = net.nodes[node].pos
		net.add_road("local", PackedVector2Array([np, np + Vector2(0, 20), np + Vector2(3, 50), np + Vector2(0, 80)]), node, -1, {"name": "Court", "zone": "apartments"})
		net.add_road("local", PackedVector2Array([np, np + Vector2(0, -14), np + Vector2(-2, -28), np + Vector2(0, -42)]), node, -1, {"name": "Court", "zone": "apartments"})
	# commercial strip: a service road behind East Road's shops
	var back := net.node_at_or_split(Vector2(452, 30), 14.0)
	var bn: Vector2 = net.nodes[back].pos
	net.add_road("service", PackedVector2Array([bn, bn + Vector2(30, 0), Vector2(520, 28), Vector2(580, 34), Vector2(615, 40)]), back, -1, {"name": "Trade Road", "zone": "strip", "end_style_b": "bulb"})


# The industrial grid, farm lanes, and the road to the south.
static func _south_side(plan: WorldPlan) -> void:
	var net := plan.net
	var rng := plan.rng
	var station_top := net.node_at_or_split(Vector2(330, 206), 14.0)
	var st: Vector2 = net.nodes[station_top].pos
	var station_bottom := net.add_node(Vector2(334, 520))
	net.add_road("collector", PackedVector2Array([st, st + Vector2(1, 30), Vector2(333, 300), Vector2(330, 400), Vector2(334, 490), Vector2(334, 520)]), station_top, station_bottom,
		{"name": "Station Road", "zone": "industrial", "end_style_b": "cap"})
	# service roads west-east across the district
	for z in [300.0, 392.0, 474.0]:
		var a := net.node_at_or_split(Vector2(330, z), 14.0)
		var b := net.node_at_or_split(Vector2(452, z + 2.0), 14.0)
		if a >= 0 and b >= 0 and a != b:
			_link(net, rng, "service", a, b, 2.0, "Works Road", "industrial")
		var c := net.node_at_or_split(Vector2(570, z + 8.0), 20.0)
		if b >= 0 and c >= 0 and b != c:
			_link(net, rng, "service", b, c, 2.0, "Works Road", "industrial")
	# farm lanes off Mill Road in the south-west
	var l1 := net.node_at_or_split(Vector2(-330, 224), 14.0)
	var l1p: Vector2 = net.nodes[l1].pos
	net.add_road("lane", PackedVector2Array([l1p, l1p + Vector2(0, 30), Vector2(-352, 300), Vector2(-374, 372), Vector2(-348, 440), Vector2(-364, 505)]), l1, -1,
		{"name": "Orchard Lane", "zone": "farm", "end_style_b": "cap"})
	var l2 := net.node_at_or_split(Vector2(-150, 217), 14.0)
	var l2p: Vector2 = net.nodes[l2].pos
	net.add_road("lane", PackedVector2Array([l2p, l2p + Vector2(0, 30), Vector2(-165, 300), Vector2(-140, 360), Vector2(-170, 430)]), l2, -1,
		{"name": "Creek Lane", "zone": "farm", "end_style_b": "cap"})


# Footpaths through the park along the creek.
static func _park_paths(plan: WorldPlan) -> void:
	var net := plan.net
	# the promenade, west of the creek, from Main Street's end of the park down to Mill Road
	var top := net.node_at_or_split(Vector2(150, -150), 14.0)
	var ts: Vector2 = net.nodes[top].pos
	var bottom := net.node_at_or_split(Vector2(160, MILL_Z - 2.0), 14.0)
	var bs: Vector2 = net.nodes[bottom].pos
	net.add_road("path", PackedVector2Array([ts, ts + Vector2(8, 25), Vector2(176, -75), Vector2(196, -20), Vector2(204, 40), Vector2(196, 100), Vector2(178, 150), bs + Vector2(0, -25), bs]),
		top, bottom, {"name": "Promenade", "zone": "park"})
	# dirt tracks through the woods: along the creek's south bank from Mill Road out to the farms, and from Ridge Road up towards the lake
	if not plan.creek.is_empty():
		# the Creek Trail keeps 28 m off the creek, on its north-western side, from Mill Road out towards the farms
		var cpts: PackedVector2Array = plan.creek.pts
		var ctrl := PackedVector2Array()
		var k := 0
		while k < cpts.size():
			if cpts[k].y > 228.0 and cpts[k].y < 500.0:
				var tangent := (cpts[mini(k + 2, cpts.size() - 1)] - cpts[maxi(k - 2, 0)]).normalized()
				var nrm := Geo.left_of(tangent)
				if nrm.dot(Vector2(-1, -1)) < 0.0:
					nrm = -nrm
				ctrl.append(cpts[k] + nrm * 28.0)
				k += 14
			else:
				k += 1
		if ctrl.size() >= 4:
			var mill := net.node_at_or_split(Vector2(ctrl[0].x, MILL_Z), 14.0)
			if mill >= 0:
				var mp: Vector2 = net.nodes[mill].pos
				ctrl.insert(0, mp)
				net.add_road("track", ctrl, mill, -1, {"name": "Creek Trail", "zone": "trail", "end_style_b": "cap"})
	var ridge := net.node_at_or_split(Vector2(205, -166), 14.0)
	if ridge >= 0:
		var rp: Vector2 = net.nodes[ridge].pos
		net.add_road("track", PackedVector2Array([rp, rp + Vector2(10, -30), Vector2(225, -215), Vector2(255, -260), Vector2(285, -300)]),
			ridge, -1, {"name": "Lake Trail", "zone": "trail", "end_style_b": "cap"})


# ---- lots -----------------------------------------------------------------------------------------------------------------------------------

static func _zones() -> Dictionary:
	var ranch: Array = [["house_0", 1.0], ["house_1", 1.0], ["house_2", 1.0], ["house_3", 1.0], ["house_4", 1.0], ["house_5", 1.0], ["house_6", 1.0], ["house_7", 1.0]]
	var bungalows: Array = [["bungalow_a", 1.2], ["bungalow_b", 1.2], ["bungalow_c", 1.2]]
	var two_storey: Array = [["twostorey_a", 1.0], ["twostorey_b", 0.7], ["twostorey_c", 0.9], ["twostorey_e", 0.6]]
	var commercial := {"fence": false, "side_drive": false, "yard": "paved", "paving": "asphalt", "bays": true}
	return {
		"old": {"types": ranch + bungalows + two_storey, "lot_w": Vector2(17, 26), "setback": Vector2(7, 9.5), "max_depth": 34.0, "gap": 0.04, "wild": Vector3(0.35, 0.45, 0.2)},
		"cul": {"types": ranch + bungalows + two_storey + [["twostorey_d", 0.8]], "lot_w": Vector2(21, 29), "setback": Vector2(8, 12), "max_depth": 40.0, "gap": 0.02, "wild": Vector3(0.5, 0.4, 0.1)},
		"estate": {"types": [["twostorey_d", 2.0], ["twostorey_b", 1.0], ["twostorey_e", 1.4], ["twostorey_c", 0.8]], "lot_w": Vector2(34, 46), "setback": Vector2(16, 26), "max_depth": 64.0, "gap": 0.1, "wild": Vector3(0.3, 0.4, 0.3), "fence": false},
		"hill": {"types": [["house_3", 1.0], ["bungalow_b", 1.0], ["cabin_b", 0.6]], "lot_w": Vector2(30, 40), "setback": Vector2(12, 18), "max_depth": 40.0, "gap": 0.7,
			"wild": Vector3(0.1, 0.4, 0.5), "fence": false,
			"bulb": {"types": [["church_a", 1.0]], "lot_w": Vector2(18, 22), "setback": Vector2(6, 9), "max_depth": 60.0, "gap": 0.0, "max_count": 1, "fence": false, "side_drive": false,
				"wild": Vector3(0.2, 0.5, 0.3), "walls": [["siding", 2.0], ["stucco", 1.0], ["brick", 1.0]]}},
		"farm": {"types": [["twostorey_a", 1.0], ["twostorey_c", 0.6], ["house_7", 0.8], ["barn_a", 1.5], ["barn_b", 1.2], ["cabin_a", 0.3]], "lot_w": Vector2(40, 64), "setback": Vector2(16, 28),
			"max_depth": 80.0, "gap": 0.25, "wild": Vector3(0.1, 0.4, 0.5), "fence": false, "walls": [["siding", 1.0]]},
		"lake": {"types": [["cabin_a", 2.0], ["cabin_b", 2.0], ["bungalow_b", 0.6]], "lot_w": Vector2(24, 34), "setback": Vector2(10, 16), "max_depth": 60.0, "gap": 0.3,
			"wild": Vector3(0.2, 0.4, 0.4), "fence": false},
		"downtown": {"types": [["shop_a", 1.0], ["shop_b", 1.0], ["shop_c", 1.0], ["diner_a", 0.12]], "lot_w": Vector2(8, 9), "tight": true, "tight_gap": 0.4, "urban": true, "setback": Vector2(0.8, 1.6),
			"max_depth": 24.0, "gap": 0.0, "wild": Vector3(0.1, 0.35, 0.55), "fence": false, "side_drive": false, "margin": 0.3, "walls": [["brick", 2.0], ["factory_brick", 1.0], ["stucco", 1.0], ["concrete_wall", 0.5]]},
		"apartments": {"types": [["apartment_a", 1.0], ["apartment_b", 1.0]], "lot_w": Vector2(26, 32), "setback": Vector2(8, 11), "max_depth": 34.0, "gap": 0.05,
			"wild": Vector3(0.2, 0.4, 0.4)}.merged(commercial),
		"strip": {"types": [["strip_a", 1.0], ["strip_b", 1.0], ["supermarket_a", 0.8], ["diner_a", 0.3]], "lot_w": Vector2(30, 40), "setback": Vector2(19, 24), "max_depth": 62.0,
			"gap": 0.0, "wild": Vector3(0.15, 0.4, 0.45)}.merged(commercial),
		"industrial": {"types": [["warehouse_a", 1.0], ["warehouse_b", 1.0], ["warehouse_c", 1.0]], "lot_w": Vector2(34, 56), "setback": Vector2(12, 18), "max_depth": 72.0, "gap": 0.1,
			"wild": Vector3(0.1, 0.3, 0.6), "bays": false, "paving": "gravel"}.merged({"fence": false, "side_drive": false, "yard": "paved"}),
	}


# Special places, placed before the zones fill in the rest so that ordinary lots do not take their ground.
static func _landmarks() -> Array:
	var commercial := {"fence": false, "side_drive": false, "yard": "paved", "gap": 0.0, "max_count": 1}
	return [
		{"road": "School Street", "s_from": 26.0, "s_to": 160.0, "prm": {"types": [["school_a", 1.0], ["school_b", 1.0]], "lot_w": Vector2(58, 66), "setback": Vector2(16, 20),
			"max_depth": 44.0, "zone": "school", "paving": "asphalt", "bays": true, "wild": Vector3(0.3, 0.5, 0.2)}.merged(commercial)},
		{"road": "Church Street", "s_from": 40.0, "s_to": 125.0, "prm": {"types": [["town_hall_a", 1.0]], "lot_w": Vector2(28, 33), "setback": Vector2(11, 15),
			"max_depth": 36.0, "zone": "civic", "wild": Vector3(0.3, 0.5, 0.2)}.merged({"fence": false, "side_drive": false, "gap": 0.0, "max_count": 1})},
		{"road": "Main Street", "nth": 2, "s_from": 4.0, "s_to": 90.0, "prm": {"types": [["fire_station_a", 1.0]], "lot_w": Vector2(21, 25), "setback": Vector2(7, 10),
			"max_depth": 34.0, "zone": "civic", "paving": "concrete", "bays": false, "wild": Vector3(0.3, 0.5, 0.2)}.merged(commercial)},
		{"road": "East Road", "nth": 0, "s_from": 18.0, "s_to": 110.0, "prm": {"types": [["petrol_a", 1.0]], "lot_w": Vector2(26, 30), "setback": Vector2(15.5, 17.0),
			"max_depth": 30.0, "zone": "strip", "paving": "concrete", "bays": false, "wild": Vector3(0.3, 0.5, 0.2)}.merged(commercial)},
	]


static func _road_named(plan: WorldPlan, road_name: String, nth: int) -> int:
	var seen := 0
	for r: Dictionary in plan.net.roads:
		if r.name == road_name:
			if seen == nth:
				return r.id
			seen += 1
	return -1


static func _place_lots(plan: WorldPlan) -> void:
	var zones := _zones()
	for spec: Dictionary in _landmarks():
		var rid := _road_named(plan, spec.road, int(spec.get("nth", 0)))
		if rid < 0:
			continue
		var prm: Dictionary = (spec.prm as Dictionary).duplicate()
		prm["s_from"] = spec.get("s_from", 0.0)
		prm["s_to"] = spec.get("s_to", 1e9)
		for side in [1, -1]:
			if LotPlacer.place_row(plan, rid, side, prm) > 0:
				break
	for r: Dictionary in plan.net.roads:
		var zone: String = r.opts.get("zone", "")
		if not zones.has(zone):
			continue
		if r.kind in ["arterial", "alley", "path", "track"]:
			continue
		var prm: Dictionary = (zones[zone] as Dictionary).duplicate()
		prm.erase("bulb")
		prm["zone"] = zone
		for side in [1, -1]:
			LotPlacer.place_row(plan, r.id, side, prm)
	# round the turning circles of cul-de-sacs
	for n: Dictionary in plan.net.nodes:
		if n.style != "bulb" or n.edges.size() != 1:
			continue
		var zone: String = plan.net.roads[n.edges[0].road].opts.get("zone", "")
		if zones.has(zone):
			var prm: Dictionary = (zones[zone] as Dictionary).duplicate()
			if prm.has("bulb"):
				prm = (prm.bulb as Dictionary).duplicate()
			prm["zone"] = zone
			LotPlacer.place_around(plan, n.id, prm)
	LotPlacer.level_buildings(plan)
