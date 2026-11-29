# Small 2D geometry helpers for the world generator. Everything here works on the ground plane: a Vector2 is (x, z) in metres.
class_name Geo
extends RefCounted


# A smooth curve through the control points (centripetal Catmull-Rom, so it never loops or overshoots), as a dense polyline.
static func spline(ctrl: PackedVector2Array, per_segment: int = 12) -> PackedVector2Array:
	var n := ctrl.size()
	if n < 3:
		return ctrl.duplicate()
	var out := PackedVector2Array()
	out.append(ctrl[0])
	for i in n - 1:
		var p0 := ctrl[maxi(i - 1, 0)] if i > 0 else ctrl[0] * 2.0 - ctrl[1]
		var p1 := ctrl[i]
		var p2 := ctrl[i + 1]
		var p3 := ctrl[i + 2] if i + 2 < n else ctrl[n - 1] * 2.0 - ctrl[n - 2]
		var t0 := 0.0
		var t1 := t0 + pow(maxf(p0.distance_to(p1), 1e-4), 0.5)
		var t2 := t1 + pow(maxf(p1.distance_to(p2), 1e-4), 0.5)
		var t3 := t2 + pow(maxf(p2.distance_to(p3), 1e-4), 0.5)
		for k in range(1, per_segment + 1):
			var t := t1 + (t2 - t1) * float(k) / per_segment
			var a1 := p0 * ((t1 - t) / (t1 - t0)) + p1 * ((t - t0) / (t1 - t0))
			var a2 := p1 * ((t2 - t) / (t2 - t1)) + p2 * ((t - t1) / (t2 - t1))
			var a3 := p2 * ((t3 - t) / (t3 - t2)) + p3 * ((t - t2) / (t3 - t2))
			var b1 := a1 * ((t2 - t) / (t2 - t0)) + a2 * ((t - t0) / (t2 - t0))
			var b2 := a2 * ((t3 - t) / (t3 - t1)) + a3 * ((t - t1) / (t3 - t1))
			out.append(b1 * ((t2 - t) / (t2 - t1)) + b2 * ((t - t1) / (t2 - t1)))
	return out


# The polyline re-sampled at an even spacing close to `step` (the two ends are kept exactly).
static func resample(pts: PackedVector2Array, step: float) -> PackedVector2Array:
	var cum := cumulative(pts)
	var length: float = cum[cum.size() - 1]
	if length < 1e-4:
		return pts.duplicate()
	var count := maxi(1, int(round(length / step)))
	var out := PackedVector2Array()
	for i in count + 1:
		out.append(point_at(pts, cum, length * float(i) / count))
	return out


static func cumulative(pts: PackedVector2Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	cum.resize(pts.size())
	var s := 0.0
	for i in pts.size():
		if i > 0:
			s += pts[i].distance_to(pts[i - 1])
		cum[i] = s
	return cum


static func length_of(pts: PackedVector2Array) -> float:
	var s := 0.0
	for i in range(1, pts.size()):
		s += pts[i].distance_to(pts[i - 1])
	return s


# The index i such that cum[i] <= s < cum[i + 1] (clamped to a valid segment).
static func segment_index(cum: PackedFloat32Array, s: float) -> int:
	var lo := 0
	var hi := cum.size() - 1
	while hi - lo > 1:
		var mid := (lo + hi) >> 1
		if cum[mid] <= s:
			lo = mid
		else:
			hi = mid
	return lo


static func point_at(pts: PackedVector2Array, cum: PackedFloat32Array, s: float) -> Vector2:
	if s <= 0.0:
		return pts[0]
	if s >= cum[cum.size() - 1]:
		return pts[pts.size() - 1]
	var i := segment_index(cum, s)
	var seg := cum[i + 1] - cum[i]
	return pts[i].lerp(pts[i + 1], (s - cum[i]) / seg if seg > 1e-6 else 0.0)


# The unit direction of travel at arc length s (averaged over a few metres so it is steady on a sampled curve).
static func tangent_at(pts: PackedVector2Array, cum: PackedFloat32Array, s: float, window: float = 2.0) -> Vector2:
	var length: float = cum[cum.size() - 1]
	var a := point_at(pts, cum, clampf(s - window, 0.0, length))
	var b := point_at(pts, cum, clampf(s + window, 0.0, length))
	var d := b - a
	if d.length() < 1e-6:
		d = pts[pts.size() - 1] - pts[0]
	return d.normalized()


static func left_of(d: Vector2) -> Vector2:
	return Vector2(-d.y, d.x)


# The closest point of a polyline to p: {s, dist, point, index}.
static func closest_on_polyline(pts: PackedVector2Array, cum: PackedFloat32Array, p: Vector2) -> Dictionary:
	var best := {"dist": INF, "s": 0.0, "point": pts[0], "index": 0}
	for i in pts.size() - 1:
		var a := pts[i]
		var ab := pts[i + 1] - a
		var l2 := ab.length_squared()
		var t := 0.0 if l2 < 1e-9 else clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var q := a + ab * t
		var d := q.distance_to(p)
		if d < best.dist:
			best = {"dist": d, "s": cum[i] + t * sqrt(l2), "point": q, "index": i}
	return best


# Where the line p + s*d meets the line q + t*e: Vector2(s, t), or null if they are parallel.
static func line_hit(p: Vector2, d: Vector2, q: Vector2, e: Vector2) -> Variant:
	var det := d.x * e.y - d.y * e.x
	if absf(det) < 1e-9:
		return null
	var w := q - p
	return Vector2((w.x * e.y - w.y * e.x) / det, (w.x * d.y - w.y * d.x) / det)


# Do the segments a-b and c-d cross? Returns the crossing point or null.
static func segments_cross(a: Vector2, b: Vector2, c: Vector2, d: Vector2) -> Variant:
	var hit: Variant = line_hit(a, b - a, c, d - c)
	if hit == null:
		return null
	var h: Vector2 = hit
	if h.x < 0.0 or h.x > 1.0 or h.y < 0.0 or h.y > 1.0:
		return null
	return a + (b - a) * h.x


# The four corners of an oriented rectangle: its centre, the direction of its "width" axis, and half sizes.
static func rect_corners(centre: Vector2, axis: Vector2, half_w: float, half_d: float) -> PackedVector2Array:
	var n := left_of(axis)
	return PackedVector2Array([centre - axis * half_w - n * half_d, centre + axis * half_w - n * half_d,
		centre + axis * half_w + n * half_d, centre - axis * half_w + n * half_d])


# Signed area (positive when the points run counter-clockwise in the x/z plane drawn with x right and z up).
static func area(poly: PackedVector2Array) -> float:
	var a := 0.0
	for i in poly.size():
		var p := poly[i]
		var q := poly[(i + 1) % poly.size()]
		a += p.x * q.y - q.x * p.y
	return a * 0.5


static func smoothstep01(x: float) -> float:
	var t := clampf(x, 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


# A cheap, stable hash of integers to 0..1, for deterministic choices that must not depend on the order things are generated in.
static func hash01(a: int, b: int = 0, c: int = 0) -> float:
	var h := (a * 73856093) ^ (b * 19349663) ^ (c * 83492791)
	h = (h ^ (h >> 13)) * 1274126177
	h = h ^ (h >> 16)
	return float(h & 0xFFFFFF) / 16777216.0
