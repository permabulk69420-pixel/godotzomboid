# What is where, at 2 m resolution, across the whole world: roads, buildings, yards, water, paving. Used while planning (does this lot
# fit? is the next building clear of the road?) and while placing trees and props (keep them off paths and walls). Read-only afterwards.
class_name OccGrid
extends RefCounted

const CELL := 2.0
const ROAD := 1          # carriageway, kerbs, verges, footpaths, junctions
const BUILDING := 2      # a building footprint with a margin
const LOT := 4           # a lot's yard, claimed so neighbours and opposite lots do not overlap
const WATER := 8
const PAVED := 16        # parking lots, plazas, yards of concrete
const CLEAR := 32        # kept clear of trees and props (landmarks, paths, view lines)
const HARD := ROAD | BUILDING | WATER | CLEAR

var half := 640.0
var n := 0
var data := PackedByteArray()


func _init(half_extent: float = 640.0) -> void:
	half = half_extent
	n = int(ceil(half * 2.0 / CELL))
	data.resize(n * n)
	data.fill(0)


func _ix(v: float) -> int:
	return clampi(int(floor((v + half) / CELL)), 0, n - 1)


func at(x: float, z: float) -> int:
	if x < -half or x >= half or z < -half or z >= half:
		return HARD
	return data[_ix(z) * n + _ix(x)]


func has(x: float, z: float, mask: int) -> bool:
	return (at(x, z) & mask) != 0


func stamp_capsule(a: Vector2, b: Vector2, radius: float, flag: int) -> void:
	var lo := Vector2(minf(a.x, b.x), minf(a.y, b.y)) - Vector2(radius, radius)
	var hi := Vector2(maxf(a.x, b.x), maxf(a.y, b.y)) + Vector2(radius, radius)
	var ab := b - a
	var l2 := ab.length_squared()
	for iz in range(_ix(lo.y), _ix(hi.y) + 1):
		var z := (iz + 0.5) * CELL - half
		for ix in range(_ix(lo.x), _ix(hi.x) + 1):
			var p := Vector2((ix + 0.5) * CELL - half, z)
			var t := 0.0 if l2 < 1e-9 else clampf((p - a).dot(ab) / l2, 0.0, 1.0)
			if (a + ab * t).distance_squared_to(p) <= radius * radius:
				data[iz * n + ix] |= flag


func stamp_disc(c: Vector2, r: float, flag: int) -> void:
	stamp_capsule(c, c, r, flag)


# An oriented rectangle: centre, the direction of its "width" axis, half width along that axis and half depth across it.
func stamp_rect(centre: Vector2, axis: Vector2, hw: float, hd: float, flag: int) -> void:
	var nrm := Geo.left_of(axis)
	var reach := hw + hd
	for iz in range(_ix(centre.y - reach), _ix(centre.y + reach) + 1):
		var z := (iz + 0.5) * CELL - half
		for ix in range(_ix(centre.x - reach), _ix(centre.x + reach) + 1):
			var d := Vector2((ix + 0.5) * CELL - half, z) - centre
			if absf(d.dot(axis)) <= hw and absf(d.dot(nrm)) <= hd:
				data[iz * n + ix] |= flag


func stamp_polygon(poly: PackedVector2Array, flag: int) -> void:
	if poly.size() < 3:
		return
	var lo := poly[0]
	var hi := poly[0]
	for p in poly:
		lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.y))
		hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.y))
	for iz in range(_ix(lo.y), _ix(hi.y) + 1):
		var z := (iz + 0.5) * CELL - half
		for ix in range(_ix(lo.x), _ix(hi.x) + 1):
			if Geometry2D.is_point_in_polygon(Vector2((ix + 0.5) * CELL - half, z), poly):
				data[iz * n + ix] |= flag


# Is any cell of the rectangle marked with something in `mask`?
func rect_hits(centre: Vector2, axis: Vector2, hw: float, hd: float, mask: int) -> bool:
	var nrm := Geo.left_of(axis)
	var reach := hw + hd
	for iz in range(_ix(centre.y - reach), _ix(centre.y + reach) + 1):
		var z := (iz + 0.5) * CELL - half
		for ix in range(_ix(centre.x - reach), _ix(centre.x + reach) + 1):
			if (data[iz * n + ix] & mask) == 0:
				continue
			var d := Vector2((ix + 0.5) * CELL - half, z) - centre
			if absf(d.dot(axis)) <= hw and absf(d.dot(nrm)) <= hd:
				return true
	return false


# How far from `from` along `dir` the way stays free of `mask` (checked every 2 m), up to max_d.
func free_run(from: Vector2, dir: Vector2, max_d: float, mask: int) -> float:
	var d := 0.0
	while d < max_d:
		if has(from.x + dir.x * d, from.y + dir.y * d, mask):
			return d
		d += CELL
	return max_d
