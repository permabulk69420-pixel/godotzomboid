# The ground of the whole world as ONE function of (x, z): height(x, z). Because it is a pure function, any chunk can sample it on its
# own, neighbouring chunks agree exactly along their shared edge (no cracks, no seams), and nothing has to be stored for the whole map.
#
#   natural ground  =  broad hills and basins (blobs) + layered noise (calm where the land is built on, rolling where it is wild)
#   then "stamps" reshape it: a channel for the creek, level beds under roads and lot pads, each blending back into the land around.
#
# Stamps live in a coarse grid so a lookup only visits the few that are near the point. Plan code adds stamps while the world is being
# laid out, then calls build_index() once; after that the terrain is read-only (and safe to read from worker threads).
class_name WorldTerrain
extends RefCounted

const GRID_CELL := 32.0
const BED := 0.10                  # the ground sits this far under a road surface (so the road never z-fights with it)

# stamp kinds (applied in this order: water first, then pads, then roads, so a road always wins where they overlap)
const K_CHANNEL := 0
const K_PAD := 1
const K_ROAD := 2
const SEG_STRIDE := 10             # ax az bx bz ha hb core blend kind _
const PAD_STRIDE := 9              # cx cz ux uz hx hz h blend paved

var half := 640.0
var noise_a := FastNoiseLite.new()
var noise_b := FastNoiseLite.new()
var noise_c := FastNoiseLite.new()
var blobs: Array = []              # {c: Vector2, r: float, h: float} smooth hills (+) and basins (-)
var tilt := Vector2.ZERO           # overall slope: metres of rise per metre east (x) and per metre south (y)
var wild_grid := PackedFloat32Array()   # 0 = built-up (calm ground) .. 1 = wild (rolling ground), one value per 32 m cell
var grid_n := 0
var segs := PackedFloat32Array()
var pads := PackedFloat32Array()
var _cells: Array = []             # per grid cell: PackedInt32Array of segment indices
var _pad_cells: Array = []         # per grid cell: PackedInt32Array of pad indices
var lawn_noise := FastNoiseLite.new()


func _init(seed_value: int = 1, half_extent: float = 640.0) -> void:
	half = half_extent
	noise_a.seed = seed_value
	noise_a.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise_a.frequency = 0.0042
	noise_a.fractal_octaves = 2
	noise_b.seed = seed_value + 11
	noise_b.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise_b.frequency = 0.013
	noise_b.fractal_octaves = 2
	noise_c.seed = seed_value + 23
	noise_c.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise_c.frequency = 0.055
	noise_c.fractal_octaves = 1
	lawn_noise.seed = seed_value
	lawn_noise.frequency = 0.045
	lawn_noise.fractal_octaves = 3
	grid_n = int(ceil(half * 2.0 / GRID_CELL))
	wild_grid.resize(grid_n * grid_n)
	wild_grid.fill(0.5)
	_cells.resize(grid_n * grid_n)
	_pad_cells.resize(grid_n * grid_n)
	for i in grid_n * grid_n:
		_cells[i] = PackedInt32Array()
		_pad_cells[i] = PackedInt32Array()


# ---- the natural ground ----------------------------------------------------------------------------------------------------------

func add_blob(centre: Vector2, radius: float, height: float) -> void:
	blobs.append({"c": centre, "r": radius, "h": height})


func wildness(x: float, z: float) -> float:
	var gx := (x + half) / GRID_CELL - 0.5
	var gz := (z + half) / GRID_CELL - 0.5
	var ix := clampi(int(floor(gx)), 0, grid_n - 2)
	var iz := clampi(int(floor(gz)), 0, grid_n - 2)
	var fx := clampf(gx - ix, 0.0, 1.0)
	var fz := clampf(gz - iz, 0.0, 1.0)
	var a := wild_grid[iz * grid_n + ix]
	var b := wild_grid[iz * grid_n + ix + 1]
	var c := wild_grid[(iz + 1) * grid_n + ix]
	var d := wild_grid[(iz + 1) * grid_n + ix + 1]
	return lerpf(lerpf(a, b, fx), lerpf(c, d, fx), fz)


func base_height(x: float, z: float) -> float:
	var h := tilt.x * x + tilt.y * z
	for blob: Dictionary in blobs:
		var c: Vector2 = blob.c
		var dx := x - c.x
		var dz := z - c.y
		var r: float = blob.r
		var d2 := dx * dx + dz * dz
		if d2 < r * r:
			h += float(blob.h) * (0.5 + 0.5 * cos(sqrt(d2) / r * PI))
	var wild := wildness(x, z)
	var calm := lerpf(0.16, 1.0, wild)
	h += (noise_a.get_noise_2d(x, z) * 5.0 + noise_b.get_noise_2d(x, z) * 1.5) * calm + noise_c.get_noise_2d(x, z) * 0.22 * (0.4 + wild)
	return h


# ---- stamps ------------------------------------------------------------------------------------------------------------------------

# A strip of ground set to the heights ha..hb (plus `offset` is already included by the caller) within `core` of the segment a-b,
# blending back to the natural ground over `blend` metres.
func add_segment(a: Vector2, b: Vector2, ha: float, hb: float, core: float, blend: float, kind: int) -> void:
	segs.append_array(PackedFloat32Array([a.x, a.y, b.x, b.y, ha, hb, core, blend, float(kind), 0.0]))


# An oriented level rectangle: centre, direction of its width axis, half sizes, height; `paved` ones sit a little lower (for the paving on top).
func add_pad(centre: Vector2, axis: Vector2, half_w: float, half_d: float, height: float, blend: float, paved: bool = false) -> void:
	pads.append_array(PackedFloat32Array([centre.x, centre.y, axis.x, axis.y, half_w, half_d, height, blend, 1.0 if paved else 0.0]))


func build_index() -> void:
	# (built with plain Arrays, which are shared by reference, then packed: a packed array pulled out of a container is a copy)
	var seg_lists: Array = []
	var pad_lists: Array = []
	for i in grid_n * grid_n:
		seg_lists.append([])
		pad_lists.append([])
	# segments bucket-sorted by kind, so that within a cell water comes before roads
	var order: Array = [[], [], []]
	for i in segs.size() / SEG_STRIDE:
		order[int(segs[i * SEG_STRIDE + 8])].append(i)
	for kind in 3:
		for i: int in order[kind]:
			var o := i * SEG_STRIDE
			var reach := segs[o + 6] + segs[o + 7]
			var lo_x := minf(segs[o], segs[o + 2]) - reach
			var hi_x := maxf(segs[o], segs[o + 2]) + reach
			var lo_z := minf(segs[o + 1], segs[o + 3]) - reach
			var hi_z := maxf(segs[o + 1], segs[o + 3]) + reach
			for cz in range(_cell_of(lo_z), _cell_of(hi_z) + 1):
				for cx in range(_cell_of(lo_x), _cell_of(hi_x) + 1):
					(seg_lists[cz * grid_n + cx] as Array).append(i)
	for i in pads.size() / PAD_STRIDE:
		var o := i * PAD_STRIDE
		var reach := maxf(pads[o + 4], pads[o + 5]) * 1.42 + pads[o + 7]
		for cz in range(_cell_of(pads[o + 1] - reach), _cell_of(pads[o + 1] + reach) + 1):
			for cx in range(_cell_of(pads[o] - reach), _cell_of(pads[o] + reach) + 1):
				(pad_lists[cz * grid_n + cx] as Array).append(i)
	for i in grid_n * grid_n:
		_cells[i] = PackedInt32Array(seg_lists[i])
		_pad_cells[i] = PackedInt32Array(pad_lists[i])


func _cell_of(v: float) -> int:
	return clampi(int(floor((v + half) / GRID_CELL)), 0, grid_n - 1)


# The ground height at (x, z), stamps included: lot pads, then roads (a road wins where they overlap), then water channels last (so a
# creek always cuts through a bridge's approach rather than being filled in by it).
func height(x: float, z: float) -> float:
	var h := base_height(x, z)
	var cell := _cell_of(z) * grid_n + _cell_of(x)
	var seg_list: PackedInt32Array = _cells[cell]
	var pad_list: PackedInt32Array = _pad_cells[cell]
	for i in pad_list:
		h = _apply_pad(h, x, z, i * PAD_STRIDE)
	h = _apply_nearest(h, seg_list, K_ROAD, x, z)
	return _apply_nearest(h, seg_list, K_CHANNEL, x, z)


# Of all the strip stamps of one kind that reach the point, only the one it is nearest to (relative to its reach) applies. Applying them
# all in turn would let the end cap of a neighbouring piece of the same road override the piece the point is actually beside.
func _apply_nearest(h: float, list: PackedInt32Array, kind: int, x: float, z: float) -> float:
	var best_q := 1.0
	var best_o := -1
	var best_t := 0.0
	var best_d := 0.0
	for i in list:
		var o := i * SEG_STRIDE
		if int(segs[o + 8]) != kind:
			continue
		var ax := segs[o]
		var az := segs[o + 1]
		var abx := segs[o + 2] - ax
		var abz := segs[o + 3] - az
		var l2 := abx * abx + abz * abz
		var t := 0.0
		if l2 > 1e-6:
			t = clampf(((x - ax) * abx + (z - az) * abz) / l2, 0.0, 1.0)
		var dx := x - (ax + abx * t)
		var dz := z - (az + abz * t)
		var d := sqrt(dx * dx + dz * dz)
		var q := d / (segs[o + 6] + segs[o + 7])
		if q < best_q:
			best_q = q
			best_o = o
			best_t = t
			best_d = d
	if best_o < 0:
		return h
	var core := segs[best_o + 6]
	var blend := segs[best_o + 7]
	var target := lerpf(segs[best_o + 4], segs[best_o + 5], best_t)
	if kind == K_CHANNEL:
		# the creek: a bed under the water, banks that rise clear of it, then the natural ground
		if best_d <= core:
			return lerpf(h, target, 0.97)
		var u := Geo.smoothstep01((best_d - core) / blend)
		var bank := maxf(h, target + 0.9 + 0.1 * (best_d - core))
		return lerpf(target, bank, u)
	if best_d <= core:
		return target
	return lerpf(target, h, Geo.smoothstep01((best_d - core) / blend))


func _apply_pad(h: float, x: float, z: float, o: int) -> float:
	var dx := x - pads[o]
	var dz := z - pads[o + 1]
	var ux := pads[o + 2]
	var uz := pads[o + 3]
	var lx := absf(dx * ux + dz * uz) - pads[o + 4]
	var lz := absf(-dx * uz + dz * ux) - pads[o + 5]
	var blend := pads[o + 7]
	var d := sqrt(maxf(lx, 0.0) * maxf(lx, 0.0) + maxf(lz, 0.0) * maxf(lz, 0.0))
	if d >= blend:
		return h
	var target := pads[o + 6] - (0.06 if pads[o + 8] > 0.5 else 0.0)
	return lerpf(target, h, Geo.smoothstep01(d / blend))


func slope(x: float, z: float, span: float = 2.0) -> float:
	var dx := (height(x + span, z) - height(x - span, z)) / (2.0 * span)
	var dz := (height(x, z + span) - height(x, z - span)) / (2.0 * span)
	return sqrt(dx * dx + dz * dz)


func normal(x: float, z: float, span: float = 1.0) -> Vector3:
	var dx := height(x + span, z) - height(x - span, z)
	var dz := height(x, z + span) - height(x, z - span)
	return Vector3(-dx, 2.0 * span, -dz).normalized()


# The colour of the grass at a point: slow patches of lusher, drier, darker grass, so the tiling texture never shows its repeat.
# `wild` pushes it towards long, dry growth.
func lawn_colour(x: float, z: float, wild: float = 0.0) -> Color:
	var n := lawn_noise.get_noise_2d(x, z)
	var dry := clampf(lawn_noise.get_noise_2d(x * 0.6 + 400.0, z * 0.6) * 1.6 + 0.2 + wild * 0.35, 0.0, 1.0)
	var lush := Color(0.82, 0.98, 0.78)
	var parched := Color(1.08, 1.0, 0.74)
	return lush.lerp(parched, dry) * (0.88 + 0.18 * n)
