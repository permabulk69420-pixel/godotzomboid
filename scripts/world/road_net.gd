# The road network: a graph of roads (curved centre lines between junction nodes) turned into ground meshes.
#
#   roads  - a kind (see RoadProfiles) and a dense polyline, sampled every ~3 m, with a surface height at each sample
#   nodes  - where roads meet or end. A junction gets a carriageway polygon with rounded corners (fillets); a dead end gets a
#            cul-de-sac turning circle; both are ringed by the same kerb / verge / footpath bands as the roads, so they join up exactly.
#
# Roads stop short of a node by their "mouth" distance, which is where the junction geometry takes over. Everything is plain data until
# emit_*() is called, and emit_*() only fills MeshBatch arrays, so it can run on a worker thread.
#
# Plan coordinates: Vector2(x, z) in metres. "Left" of a direction d is Vector2(-d.y, d.x).
class_name RoadNet
extends RefCounted

const SAMPLE := 3.0
const MOUTH_MARGIN := 0.4

# which batch (one per ground material) each band surface goes into, and its shade
const BATCH := {"asphalt": "asphalt", "asphalt_marked": "asphalt", "kerb": "concrete", "kerb_face": "concrete", "footpath": "concrete",
	"path_face": "concrete", "verge": "lawn", "paving": "paving", "gravel": "gravel", "dirt": "dirt"}
const SHADE := {"kerb": 0.86, "kerb_face": 0.74, "path_face": 0.78, "footpath": 1.0, "paving": 1.0}

var roads: Array = []
var nodes: Array = []


# ---- building the graph ------------------------------------------------------------------------------------------------------------

func add_node(pos: Vector2) -> int:
	nodes.append({"id": nodes.size(), "pos": pos, "h": 0.0, "plane": Vector2.ZERO, "edges": [], "outlines": [], "poly": PackedVector2Array(), "poly_h": PackedFloat32Array(),
		"poly_kind": "local", "style": "junction"})
	return nodes.size() - 1


func find_node(pos: Vector2, radius: float = 3.0) -> int:
	var best := -1
	var best_d := radius
	for n: Dictionary in nodes:
		var d: float = (n.pos as Vector2).distance_to(pos)
		if d <= best_d:
			best_d = d
			best = n.id
	return best


# Add a road along a smooth curve through `ctrl`. a / b are existing nodes at its two ends (new ones are made if left at -1).
# opts: end_style_a / end_style_b = "bulb" (a turning circle, the default for dead ends of street kinds) or "cap".
func add_road(kind: String, ctrl: PackedVector2Array, a: int = -1, b: int = -1, opts: Dictionary = {}) -> int:
	var pts := Geo.resample(Geo.spline(ctrl), SAMPLE)
	if a < 0:
		a = add_node(pts[0])
	if b < 0:
		b = add_node(pts[pts.size() - 1])
	pts[0] = nodes[a].pos
	pts[pts.size() - 1] = nodes[b].pos
	var id := roads.size()
	var cum := Geo.cumulative(pts)
	roads.append({"id": id, "kind": kind, "pts": pts, "cum": cum, "len": cum[cum.size() - 1], "a": a, "b": b, "opts": opts,
		"h": PackedFloat32Array(), "trim": [0.0, 0.0], "sec_s": PackedFloat32Array(), "sec_pos": PackedVector2Array(),
		"sec_dir": PackedVector2Array(), "sec_h": PackedFloat32Array(), "sec_left": PackedVector2Array(), "sec_right": PackedVector2Array(), "name": opts.get("name", "")})
	nodes[a].edges.append({"road": id, "end": 0})
	nodes[b].edges.append({"road": id, "end": 1})
	return id


# Cut a road in two at arc length s and return the new node there (so a side street can join it).
func split_road(rid: int, s: float) -> int:
	var r: Dictionary = roads[rid]
	var cum: PackedFloat32Array = r.cum
	var p := Geo.point_at(r.pts, cum, s)
	var i := Geo.segment_index(cum, s)
	var first := PackedVector2Array()
	for k in i + 1:
		first.append(r.pts[k])
	first.append(p)
	var second := PackedVector2Array([p])
	for k in range(i + 1, r.pts.size()):
		second.append(r.pts[k])
	var node_id := add_node(p)
	var old_b: int = r.b
	var new_id := roads.size()
	var cum2 := Geo.cumulative(second)
	roads.append({"id": new_id, "kind": r.kind, "pts": second, "cum": cum2, "len": cum2[cum2.size() - 1], "a": node_id, "b": old_b, "opts": r.opts,
		"h": PackedFloat32Array(), "trim": [0.0, 0.0], "sec_s": PackedFloat32Array(), "sec_pos": PackedVector2Array(),
		"sec_dir": PackedVector2Array(), "sec_h": PackedFloat32Array(), "sec_left": PackedVector2Array(), "sec_right": PackedVector2Array(), "name": r.name})
	r.pts = first
	r.cum = Geo.cumulative(first)
	r.len = r.cum[r.cum.size() - 1]
	r.b = node_id
	for e: Dictionary in nodes[old_b].edges:
		if e.road == rid and e.end == 1:
			e.road = new_id
	nodes[node_id].edges.append({"road": rid, "end": 1})
	nodes[node_id].edges.append({"road": new_id, "end": 0})
	return node_id


# The node at a point of the network: reuses a node within `snap`, splits a road if the point lies along one, otherwise makes a new node.
func node_at_or_split(pos: Vector2, snap: float = 5.0) -> int:
	var n := find_node(pos, snap)
	if n >= 0:
		return n
	var hit := nearest_road_point(pos, snap)
	if hit.is_empty():
		return add_node(pos)
	var r: Dictionary = roads[hit.road]
	if hit.s < 9.0:
		return r.a
	if float(r.len) - float(hit.s) < 9.0:
		return r.b
	return split_road(hit.road, hit.s)


# The nearest point on any road within max_dist of p: {road, s, dist, point} (empty if none).
func nearest_road_point(p: Vector2, max_dist: float) -> Dictionary:
	var best := {}
	var best_d := max_dist
	for r: Dictionary in roads:
		var hit := Geo.closest_on_polyline(r.pts, r.cum, p)
		if hit.dist < best_d:
			best_d = hit.dist
			best = {"road": r.id, "s": hit.s, "dist": hit.dist, "point": hit.point}
	return best


# ---- heights -------------------------------------------------------------------------------------------------------------------------

# Surface heights: follow the natural ground smoothly (a road does not ride every bump), and meet its node heights exactly at both ends.
const LEVEL_FLAT := 16.0          # roads follow their junction's plane this far from its centre,
const LEVEL_RAMP := 14.0          # and rejoin the lie of the land over this much more


# Heights in two passes: every road's own smoothed profile first (it follows the land without riding every bump), then each junction is
# one plane fitted to the profiles that meet there (and a little to the land round it), so its surface is planar and the ground under it can
# follow it exactly; each road then lies in that plane near the junction and eases back to its profile.
func compute_heights(base_height: Callable, floor_fn: Callable = Callable()) -> void:
	for r: Dictionary in roads:
		var count: int = r.pts.size()
		var h := PackedFloat32Array()
		h.resize(count)
		for i in count:
			h[i] = base_height.call(r.pts[i])
		for pass_i in 3:
			h = _smooth(h, 4)
		if floor_fn.is_valid():
			# where the road crosses water it must stay clear of it: lift it, then smooth so the ramps up are gentle
			var lifted := false
			for i in count:
				var f: float = floor_fn.call(r.pts[i])
				if f > h[i]:
					h[i] = f
					lifted = true
			if lifted:
				for pass_i in 2:
					h = _smooth(h, 3)
				for i in count:
					h[i] = maxf(h[i], float(floor_fn.call(r.pts[i])))
		r.h = h
	for n: Dictionary in nodes:
		_fit_node_plane(n, base_height)
	for r: Dictionary in roads:
		var h: PackedFloat32Array = r.h
		var count := h.size()
		var da: float = float(nodes[r.a].h) - h[0]
		var db: float = float(nodes[r.b].h) - h[count - 1]
		for i in count:
			var u: float = float(r.cum[i]) / maxf(float(r.len), 0.001)
			h[i] += da * (1.0 - u) + db * u
		for end in 2:
			var node: Dictionary = nodes[r.a if end == 0 else r.b]
			var npos: Vector2 = node.pos
			var plane: Vector2 = node.plane
			for i in count:
				var s: float = float(r.cum[i]) if end == 0 else float(r.len) - float(r.cum[i])
				if s >= LEVEL_FLAT + LEVEL_RAMP:
					continue
				var pt: Vector2 = r.pts[i]
				var target: float = float(node.h) + plane.x * (pt.x - npos.x) + plane.y * (pt.y - npos.y)
				h[i] = lerpf(target, h[i], Geo.smoothstep01((s - LEVEL_FLAT) / LEVEL_RAMP))
		if floor_fn.is_valid():
			for i in count:
				h[i] = maxf(h[i], float(floor_fn.call(r.pts[i])))
		r.h = h


# Least-squares plane height = c + tilt.x * dx + tilt.y * dz through the heights of the roads meeting at a node (weight 1) and of the land
# round it (weight 0.1), pulled gently towards flat where nothing says otherwise. Sets n.h (the height at the centre) and n.plane (the tilt).
func _fit_node_plane(n: Dictionary, base_height: Callable) -> void:
	var p: Vector2 = n.pos
	var pts: Array = []                                       # [dx, dz, h, weight]
	for e: Dictionary in n.edges:
		var r: Dictionary = roads[e.road]
		for s in [4.0, 8.0, 12.0, 16.0, 20.0]:
			var at: float = s if e.end == 0 else float(r.len) - s
			if at < 0.0 or at > float(r.len):
				continue
			var q := Geo.point_at(r.pts, r.cum, at)
			var i := Geo.segment_index(r.cum, at)
			var seg: float = float(r.cum[i + 1]) - float(r.cum[i])
			var hh := lerpf(float((r.h as PackedFloat32Array)[i]), float((r.h as PackedFloat32Array)[i + 1]), (at - float(r.cum[i])) / seg if seg > 1e-6 else 0.0)
			pts.append([q.x - p.x, q.y - p.y, hh, 1.0])
	pts.append([0.0, 0.0, base_height.call(p), 0.5])
	for ring in [7.0, 14.0]:
		for k in 8:
			var d := Vector2.from_angle(k * PI * 0.25) * float(ring)
			pts.append([d.x, d.y, base_height.call(p + d), 0.1])
	# normal equations for (c, a, b) with a little ridge on a and b
	var m := [[0.0, 0.0, 0.0], [0.0, 0.0, 0.0], [0.0, 0.0, 0.0]]
	var v := [0.0, 0.0, 0.0]
	for q: Array in pts:
		var row := [1.0, float(q[0]), float(q[1])]
		var w: float = q[3]
		for i in 3:
			for j in 3:
				m[i][j] += w * row[i] * row[j]
			v[i] += w * row[i] * float(q[2])
	m[1][1] += 40.0
	m[2][2] += 40.0
	var sol := _solve3(m, v)
	n.h = sol[0]
	var tilt := Vector2(sol[1], sol[2])
	if tilt.length() > 0.22:
		tilt = tilt.normalized() * 0.22
	n.plane = tilt


static func _solve3(m: Array, v: Array) -> Array:
	# Cramer's rule on a 3x3 system
	var det := _det3(m)
	if absf(det) < 1e-9:
		return [v[0] / maxf(float(m[0][0]), 1e-6), 0.0, 0.0]
	var out := []
	for col in 3:
		var t := [m[0].duplicate(), m[1].duplicate(), m[2].duplicate()]
		for row in 3:
			t[row][col] = v[row]
		out.append(_det3(t) / det)
	return out


static func _det3(m: Array) -> float:
	return (float(m[0][0]) * (float(m[1][1]) * float(m[2][2]) - float(m[1][2]) * float(m[2][1]))
		- float(m[0][1]) * (float(m[1][0]) * float(m[2][2]) - float(m[1][2]) * float(m[2][0]))
		+ float(m[0][2]) * (float(m[1][0]) * float(m[2][1]) - float(m[1][1]) * float(m[2][0])))


static func _smooth(h: PackedFloat32Array, window: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(h.size())
	for i in h.size():
		var lo := maxi(0, i - window)
		var hi := mini(h.size() - 1, i + window)
		var sum := 0.0
		for k in range(lo, hi + 1):
			sum += h[k]
		out[i] = sum / float(hi - lo + 1)
	return out


# Does traffic on road `rid` wait for the other roads at junction `nid`? (the biggest roads do not; equals give way to each other on small streets)
func gives_way(rid: int, nid: int) -> bool:
	var rank: int = RoadProfiles.RANK[roads[rid].kind]
	for e: Dictionary in nodes[nid].edges:
		var o: Dictionary = roads[e.road]
		if o.id == rid:
			continue
		var orank: int = RoadProfiles.RANK[o.kind]
		if orank > rank or (orank == rank and rank <= 2):
			return true
	return false


func height_at(rid: int, s: float) -> float:
	var r: Dictionary = roads[rid]
	var cum: PackedFloat32Array = r.cum
	var h: PackedFloat32Array = r.h
	if s <= 0.0:
		return h[0]
	if s >= cum[cum.size() - 1]:
		return h[h.size() - 1]
	var i := Geo.segment_index(cum, s)
	var seg := cum[i + 1] - cum[i]
	return lerpf(h[i], h[i + 1], (s - cum[i]) / seg if seg > 1e-6 else 0.0)


# ---- junction geometry -------------------------------------------------------------------------------------------------------------

# Build everything geometric: junction outlines, road mouths, the cross-sections of every road. Call once the graph is complete.
func finish(base_height: Callable, floor_fn: Callable = Callable()) -> void:
	compute_heights(base_height, floor_fn)
	for n: Dictionary in nodes:
		_build_node(n)
	for r: Dictionary in roads:
		_build_sections(r)


# Direction away from the node along an edge, from where the road really goes over its first stretch (steady even if it curves a little).
func _edge_dir(r: Dictionary, end: int) -> Vector2:
	var length: float = r.len
	var look := minf(14.0, length * 0.5)
	if end == 0:
		return (Geo.point_at(r.pts, r.cum, look) - (r.pts as PackedVector2Array)[0]).normalized()
	return (Geo.point_at(r.pts, r.cum, length - look) - (r.pts as PackedVector2Array)[r.pts.size() - 1]).normalized()


# Road point and steady direction (away from the node) at distance s from the node along an edge.
func _edge_frame(r: Dictionary, end: int, s: float) -> Dictionary:
	var length: float = r.len
	var at := s if end == 0 else length - s
	var p := Geo.point_at(r.pts, r.cum, at)
	var d := Geo.tangent_at(r.pts, r.cum, at, 1.5)
	if end == 1:
		d = -d
	return {"p": p, "d": d, "n": Geo.left_of(d), "h": height_at(r.id, at)}


func _build_node(n: Dictionary) -> void:
	var edges: Array = n.edges
	var k := edges.size()
	if k == 0:
		return
	var items: Array = []
	for e: Dictionary in edges:
		var r: Dictionary = roads[e.road]
		var d := _edge_dir(r, e.end)
		items.append({"road": e.road, "end": e.end, "dir": d, "n": Geo.left_of(d), "ang": atan2(d.y, d.x), "kind": r.kind,
			"a": RoadProfiles.half_of(r.kind), "mouth": 0.0})
	items.sort_custom(func(p, q): return p.ang < q.ang)
	var pos: Vector2 = n.pos
	if k == 1:
		_build_dead_end(n, items[0])
		return
	# corners between neighbouring edges, going counter-clockwise
	var corners: Array = []
	for i in k:
		var a: Dictionary = items[i]
		var b: Dictionary = items[(i + 1) % k]
		var theta := fposmod(float(b.ang) - float(a.ang), TAU)
		if k == 2 and i == 1:
			theta = fposmod(float(b.ang) - float(a.ang), TAU)
		var corner := {"a": i, "b": (i + 1) % k, "theta": theta, "straight": theta >= PI - 0.06}
		if not corner.straight:
			var hit: Variant = Geo.line_hit((a.n as Vector2) * float(a.a), a.dir, -(b.n as Vector2) * float(b.a), b.dir)
			if hit == null:
				corner.straight = true
			else:
				var sk: float = (hit as Vector2).x
				var tk: float = (hit as Vector2).y
				var radius := maxf(float(RoadProfiles.PROFILES[a.kind].fillet), float(RoadProfiles.PROFILES[b.kind].fillet))
				radius *= clampf(theta / (PI * 0.5), 0.55, 1.0)
				var tangent_len := radius / tan(theta * 0.5)
				corner["radius"] = radius
				corner["tk"] = tangent_len
				corner["sa"] = sk + tangent_len
				corner["sb"] = tk + tangent_len
				var kpt: Vector2 = pos + (a.dir as Vector2) * sk + (a.n as Vector2) * float(a.a)
				corner["centre"] = kpt + ((a.dir as Vector2) + (b.dir as Vector2)).normalized() * (radius / sin(theta * 0.5))
		corners.append(corner)
	# each edge's mouth: just beyond the furthest tangent point on either side
	for i in k:
		var left_corner: Dictionary = corners[i]                  # the corner on this edge's left
		var right_corner: Dictionary = corners[(i - 1 + k) % k]   # the corner on its right
		var m := 1.0
		if not left_corner.straight:
			m = maxf(m, float(left_corner.sa))
		if not right_corner.straight:
			m = maxf(m, float(right_corner.sb))
		items[i].mouth = m + MOUTH_MARGIN
	for i in k:
		var item: Dictionary = items[i]
		roads[item.road].trim[item.end] = item.mouth
	# the outline of the carriageway between each pair of edges, from the left side of one to the right side of the next
	var frames: Array = []
	for item: Dictionary in items:
		frames.append(_edge_frame(roads[item.road], item.end, item.mouth))
	var outlines: Array = []
	for i in k:
		var corner: Dictionary = corners[i]
		var a: Dictionary = items[corner.a]
		var b: Dictionary = items[corner.b]
		var fa: Dictionary = frames[corner.a]
		var fb: Dictionary = frames[corner.b]
		var pts := PackedVector2Array()
		var out := PackedVector2Array()
		pts.append((fa.p as Vector2) + (fa.n as Vector2) * float(a.a))
		out.append(fa.n)
		if not corner.straight:
			var radius: float = corner.radius
			var centre: Vector2 = corner.centre
			var ta: Vector2 = pos + (a.dir as Vector2) * float(corner.sa) + (a.n as Vector2) * float(a.a)
			var tb: Vector2 = pos + (b.dir as Vector2) * float(corner.sb) - (b.n as Vector2) * float(b.a)
			if ta.distance_to(pts[0]) > 0.05:
				pts.append(ta)
				out.append(a.n)
			var a0 := (ta - centre).angle()
			var a1 := (tb - centre).angle()
			var delta := wrapf(a1 - a0, -PI, PI)
			var steps := maxi(3, int(ceil(absf(delta) / 0.22)))
			for s in range(1, steps):
				var ang := a0 + delta * float(s) / steps
				var p := centre + Vector2.from_angle(ang) * radius
				pts.append(p)
				out.append((centre - p).normalized())
			var tb_end := (fb.p as Vector2) - (fb.n as Vector2) * float(b.a)
			pts.append(tb)
			out.append(-(b.n as Vector2))
			if tb.distance_to(tb_end) > 0.05:
				pts.append(tb_end)
				out.append(-(b.n as Vector2))
		else:
			pts.append((fb.p as Vector2) - (fb.n as Vector2) * float(b.a))
			out.append(-(fb.n as Vector2))
		var h := PackedFloat32Array()
		h.resize(pts.size())
		var cum := Geo.cumulative(pts)
		var total: float = maxf(cum[cum.size() - 1], 0.001)
		for j in pts.size():
			h[j] = lerpf(float(fa.h), float(fb.h), cum[j] / total)
		outlines.append({"pts": pts, "out": out, "h": h, "cum": cum, "kind_a": a.kind, "kind_b": b.kind})
	n.outlines = outlines
	var poly := PackedVector2Array()
	var poly_h := PackedFloat32Array()
	for o: Dictionary in outlines:
		for j in (o.pts as PackedVector2Array).size():
			poly.append(o.pts[j])
			poly_h.append(o.h[j])
	n.poly = poly
	n.poly_h = poly_h
	n.style = "junction"
	n.poly_kind = items[0].kind


func _build_dead_end(n: Dictionary, item: Dictionary) -> void:
	var r: Dictionary = roads[item.road]
	var end_style: String = r.opts.get("end_style_a" if item.end == 0 else "end_style_b", "bulb" if r.kind in ["local", "collector", "service", "lane"] else "cap")
	n.style = end_style
	if end_style != "bulb":
		r.trim[item.end] = 0.0
		return
	var a: float = item.a
	var bulb_r: float = r.opts.get("bulb_radius", 11.5)
	var f: float = 6.0
	var d: Vector2 = item.dir
	var nl: Vector2 = item.n
	var pos: Vector2 = n.pos
	var xf := sqrt(pow(bulb_r + f, 2.0) - pow(a + f, 2.0))
	var mouth := xf + MOUTH_MARGIN
	r.trim[item.end] = mouth
	var frame := _edge_frame(r, item.end, mouth)
	var pts := PackedVector2Array()
	var out := PackedVector2Array()
	var h := PackedFloat32Array()
	var fl := pos + d * xf + nl * (a + f)
	var fr := pos + d * xf - nl * (a + f)
	pts.append((frame.p as Vector2) + (frame.n as Vector2) * a)
	out.append(frame.n)
	var tl := pos + d * xf + nl * a
	if tl.distance_to(pts[0]) > 0.05:
		pts.append(tl)
		out.append(nl)
	# left fillet: from the road edge round to the turning circle
	var q_left := pos + (fl - pos) * (bulb_r / (bulb_r + f))
	var a0 := (tl - fl).angle()
	var a1 := (q_left - fl).angle()
	var delta := wrapf(a1 - a0, -PI, PI)
	var steps := maxi(3, int(ceil(absf(delta) / 0.2)))
	for s in range(1, steps + 1):
		var p := fl + Vector2.from_angle(a0 + delta * float(s) / steps) * f
		pts.append(p)
		out.append((fl - p).normalized())
	# the turning circle itself, the long way round
	var q_right := pos + (fr - pos) * (bulb_r / (bulb_r + f))
	var ang_l := (q_left - pos).angle()
	var ang_r := (q_right - pos).angle()
	var sweep := fposmod(ang_r - ang_l, TAU)
	if sweep < PI:
		sweep += TAU
	# going from the left side through the far side (-d) to the right side means turning counter-clockwise from ang_l
	var d_ang := d.angle()
	var ccw_through_back := absf(wrapf(ang_l + sweep * 0.5 - (d_ang + PI), -PI, PI)) < 0.5
	if not ccw_through_back:
		sweep = -(TAU - sweep)
	var csteps := maxi(8, int(ceil(absf(sweep) / 0.18)))
	for s in range(1, csteps):
		var p := pos + Vector2.from_angle(ang_l + sweep * float(s) / csteps) * bulb_r
		pts.append(p)
		out.append((p - pos).normalized())
	# right fillet, back to the road edge
	var b0 := (q_right - fr).angle()
	var tr := pos + d * xf - nl * a
	var b1 := (tr - fr).angle()
	var bdelta := wrapf(b1 - b0, -PI, PI)
	var bsteps := maxi(3, int(ceil(absf(bdelta) / 0.2)))
	pts.append(q_right)
	out.append((pos - q_right).normalized() * -1.0)
	for s in range(1, bsteps + 1):
		var p := fr + Vector2.from_angle(b0 + bdelta * float(s) / bsteps) * f
		pts.append(p)
		out.append((fr - p).normalized())
	var r_mouth := (frame.p as Vector2) - (frame.n as Vector2) * a
	if tr.distance_to(r_mouth) > 0.05:
		pts.append(r_mouth)
		out.append(-nl)
	h.resize(pts.size())
	for j in pts.size():
		h[j] = float(frame.h)
	var cum := Geo.cumulative(pts)
	n.outlines = [{"pts": pts, "out": out, "h": h, "cum": cum, "kind_a": item.kind, "kind_b": item.kind}]
	n.poly = pts
	n.poly_h = h
	n.poly_kind = item.kind


# The cross-sections a road is meshed from: at its two mouths and every sample in between.
func _build_sections(r: Dictionary) -> void:
	var s0: float = r.trim[0]
	var s1: float = float(r.len) - float(r.trim[1])
	var secs := PackedFloat32Array()
	var pos := PackedVector2Array()
	var dirs := PackedVector2Array()
	var hs := PackedFloat32Array()
	if s1 - s0 < 0.5:
		r.sec_s = secs
		r.sec_pos = pos
		r.sec_dir = dirs
		r.sec_h = hs
		return
	secs.append(s0)
	for i in r.pts.size():
		var s: float = r.cum[i]
		if s > s0 + 0.7 and s < s1 - 0.7:
			secs.append(s)
	secs.append(s1)
	for s in secs:
		pos.append(Geo.point_at(r.pts, r.cum, s))
		dirs.append(Geo.tangent_at(r.pts, r.cum, s, 1.5))
		hs.append(height_at(r.id, s))
	r.sec_s = secs
	r.sec_pos = pos
	r.sec_dir = dirs
	r.sec_h = hs
	var left := PackedVector2Array()
	var right := PackedVector2Array()
	for d: Vector2 in dirs:
		left.append(Geo.left_of(d))
		right.append(-Geo.left_of(d))
	r.sec_left = left
	r.sec_right = right


# ---- meshing -------------------------------------------------------------------------------------------------------------------------

func _batch(batches: Dictionary, key: String) -> MeshBatch:
	if not batches.has(key):
		batches[key] = MeshBatch.new()
	return batches[key]


# The road's ribbon between cross-sections k0 and k1 (inclusive), both sides. `painter` is an optional Callable(surface, Vector3) -> Color.
func emit_road(batches: Dictionary, rid: int, k0: int, k1: int, painter: Callable = Callable(), single_key: String = "") -> void:
	var r: Dictionary = roads[rid]
	var count: int = (r.sec_s as PackedFloat32Array).size()
	if count < 2:
		return
	k1 = mini(k1, count - 1)
	var uniform := [RoadProfiles.PROFILES[r.kind].side]
	_strip(batches, r.sec_pos, r.sec_left, r.sec_h, r.sec_s, uniform, k0, k1, true, 1.0, painter, single_key)
	_strip(batches, r.sec_pos, r.sec_right, r.sec_h, r.sec_s, uniform, k0, k1, true, -1.0, painter, single_key)


# A junction (or dead end): its carriageway polygon and the bands ringing it.
func emit_node(batches: Dictionary, nid: int, painter: Callable = Callable(), single_key: String = "") -> void:
	var n: Dictionary = nodes[nid]
	var poly: PackedVector2Array = n.poly
	if poly.size() >= 3:
		var clean := PackedVector2Array()
		var clean_h := PackedFloat32Array()
		for i in poly.size():
			if clean.is_empty() or clean[clean.size() - 1].distance_to(poly[i]) > 0.02:
				clean.append(poly[i])
				clean_h.append(n.poly_h[i])
		if clean.size() > 2 and clean[0].distance_to(clean[clean.size() - 1]) < 0.02:
			clean.remove_at(clean.size() - 1)
			clean_h.remove_at(clean_h.size() - 1)
		var tris := Geometry2D.triangulate_polygon(clean)
		if not tris.is_empty():
			var b := _batch(batches, single_key if single_key != "" else "asphalt")
			var base := b.vertex_count()
			for i in clean.size():
				var p := Vector3(clean[i].x, clean_h[i], clean[i].y)
				b.vertex(p, Vector3.UP, Vector2(clean[i].x, clean[i].y), _paint(painter, "asphalt", p))
			for t in range(0, tris.size(), 3):
				b.tri_facing(base + tris[t], base + tris[t + 1], base + tris[t + 2], Vector3.UP)
	for o: Dictionary in n.outlines:
		var pts: PackedVector2Array = o.pts
		if pts.size() < 2:
			continue
		var profs := []
		var total: float = maxf(o.cum[pts.size() - 1], 0.001)
		for j in pts.size():
			profs.append(RoadProfiles.blend(o.kind_a, o.kind_b, float(o.cum[j]) / total))
		_strip(batches, pts, o.out, o.h, o.cum, profs, 0, pts.size() - 1, false, 1.0, painter, single_key)


static func _paint(painter: Callable, surface: String, p: Vector3) -> Color:
	var shade: float = SHADE.get(surface, 1.0)
	if painter.is_valid():
		var c: Color = painter.call(surface, p)
		return Color(c.r * shade, c.g * shade, c.b * shade, 1.0)
	return Color(shade, shade, shade, 1.0)


# Bands along a polyline: for each pair of neighbouring points, one quad per band of the profile. `out` is the unit direction the bands
# grow away from the line (for a road side: its left or right; for a junction ring: away from the carriageway). from_centre: the line is
# the centre line (the first band starts at offset 0) instead of the carriageway edge.
func _strip(batches: Dictionary, pos: PackedVector2Array, out: PackedVector2Array, h: PackedFloat32Array, along: PackedFloat32Array,
		profs: Array, i0: int, i1: int, from_centre: bool, side: float, painter: Callable, single_key: String = "") -> void:
	for j in range(i0, i1):
		var pa: Array = profs[0] if profs.size() == 1 else profs[j]
		var pb: Array = profs[0] if profs.size() == 1 else profs[j + 1]
		var base_a: float = 0.0 if from_centre else float(pa[0][0])
		var base_b: float = 0.0 if from_centre else float(pb[0][0])
		var prev_off_a := 0.0
		var prev_off_b := 0.0
		var prev_y := 0.0
		var first := 0 if from_centre else 1
		if not from_centre:
			prev_off_a = float(pa[0][0]) - base_a
			prev_off_b = float(pb[0][0]) - base_b
			prev_y = float(pa[0][1])
		for k in range(first, 6):
			var off_a: float = float(pa[k][0]) - base_a
			var off_b: float = float(pb[k][0]) - base_b
			var y: float = float(pa[k][1])
			var yb: float = float(pb[k][1])
			var surface: String = pa[k][2]
			var d_off := absf(off_a - prev_off_a) + absf(off_b - prev_off_b)
			var d_y := absf(y - prev_y) + absf(yb - float(pb[k - 1][1] if k > 0 else 0.0))
			if d_off + d_y < 0.002:
				prev_off_a = off_a
				prev_off_b = off_b
				prev_y = y
				continue
			var b := _batch(batches, single_key if single_key != "" else BATCH[surface])
			var ya0 := prev_y
			var yb0: float = float(pb[k - 1][1]) if k > 0 else 0.0
			var out_a := out[j]
			var out_b := out[j + 1]
			var p0 := _lift(pos[j] + out_a * prev_off_a, h[j] + ya0)
			var p1 := _lift(pos[j] + out_a * off_a, h[j] + y)
			var p2 := _lift(pos[j + 1] + out_b * off_b, h[j + 1] + yb)
			var p3 := _lift(pos[j + 1] + out_b * prev_off_b, h[j + 1] + yb0)
			var vertical := d_off < 0.01
			var u0: float
			var u1: float
			var uvs: Array
			if vertical:
				uvs = [Vector2(along[j], -p0.y), Vector2(along[j], -p1.y), Vector2(along[j + 1], -p2.y), Vector2(along[j + 1], -p3.y)]
			else:
				var s0 := side if from_centre else 1.0
				var uo0 := (prev_off_a + (float(pa[0][0]) if not from_centre else 0.0)) * s0
				var uo1 := (off_a + (float(pa[0][0]) if not from_centre else 0.0)) * s0
				var uo2 := (off_b + (float(pb[0][0]) if not from_centre else 0.0)) * s0
				var uo3 := (prev_off_b + (float(pb[0][0]) if not from_centre else 0.0)) * s0
				uvs = [Vector2(uo0, along[j]), Vector2(uo1, along[j]), Vector2(uo2, along[j + 1]), Vector2(uo3, along[j + 1])]
			# which way the face points: up for flat bands, towards the carriageway for a step up, away from it for a step down
			var want := Vector3.UP
			if vertical:
				var outward := Vector3(out_a.x, 0.0, out_a.y)
				want = -outward if y > ya0 else outward
			var n := (p2 - p0).cross(p1 - p0)
			if n.length() < 1e-8:
				prev_off_a = off_a
				prev_off_b = off_b
				prev_y = y
				continue
			n = n.normalized()
			if n.dot(want) < 0.0:
				n = -n
			var col := _paint(painter, surface, p0)
			var base := b.vertex_count()
			b.vertex(p0, n, uvs[0], col)
			b.vertex(p1, n, uvs[1], col)
			b.vertex(p2, n, uvs[2], col)
			b.vertex(p3, n, uvs[3], col)
			b.quad_facing(base, base + 1, base + 2, base + 3, n)
			prev_off_a = off_a
			prev_off_b = off_b
			prev_y = y


static func _lift(p: Vector2, y: float) -> Vector3:
	return Vector3(p.x, y, p.y)
