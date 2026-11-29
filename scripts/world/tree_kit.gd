# The trees and bushes from assets/trees/trees.glb, each turned into ONE mesh (bark and leaves in a single surface, flagged in UV2.y for
# the foliage shader) ready to be a MultiMesh. Loaded on the main thread at start-up; workers only look at the info dictionaries.
class_name TreeKit
extends RefCounted

const GLB := "res://assets/trees/trees.glb"
const JSON_PATH := "res://assets/trees/trees.json"

static var meshes: Dictionary = {}          # variant name -> ArrayMesh
static var info: Dictionary = {}            # variant name -> {kind, height, crown_radius, trunk_radius, triangles}
static var packed: Dictionary = {}          # variant name -> plain arrays (v, n, uv, c, i, uv2), for merging small ones into a chunk's mesh
static var far_mesh: ArrayMesh                 # a 30-triangle stand-in for any tree, drawn when it is far away
static var far_cone: ArrayMesh                 # the same for conifers
static var _loaded := false


static func load_all() -> void:
	if _loaded:
		return
	_loaded = true
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(JSON_PATH))
	if not (parsed is Dictionary):
		push_error("TreeKit: cannot read " + JSON_PATH)
		return
	for v: Dictionary in parsed["variants"]:
		info[v.name] = v
	var root: Node = (load(GLB) as PackedScene).instantiate()
	for name: String in info:
		var batch := MeshBatch.new()
		for part in ["bark", "leaves"]:
			var node := root.find_child(name + "_" + part, true, false) as MeshInstance3D
			if node == null:
				continue
			var arrays: Array = node.mesh.surface_get_arrays(0)
			var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var n: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
			var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
			var c: PackedColorArray = arrays[Mesh.ARRAY_COLOR] if arrays[Mesh.ARRAY_COLOR] != null else PackedColorArray()
			if c.size() != v.size():
				c.resize(v.size())
				c.fill(Color.WHITE)
			var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
			var base := batch.vertex_count()
			batch.verts.append_array(v)
			batch.normals.append_array(n)
			batch.uvs.append_array(uv)
			batch.colors.append_array(c)
			var flag := PackedVector2Array()
			flag.resize(v.size())
			flag.fill(Vector2(0.0, 1.0 if part == "leaves" else 0.0))
			batch.uv2s.append_array(flag)
			for k in idx.size():
				batch.indices.append(idx[k] + base)
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, batch.to_arrays())
		meshes[name] = mesh
		packed[name] = {"v": batch.verts, "n": batch.normals, "uv": batch.uvs, "c": batch.colors, "i": batch.indices, "uv2": batch.uv2s}
	root.free()
	far_mesh = _make_far_mesh()
	far_cone = _make_far_cone()


# The stand-in trees seen from afar: plain vertex colours, smooth crown-shaped normals (so they light like the real trees' crowns do), no
# textures and no transparency, so a whole chunk's worth is one cheap draw call.
const FAR_BARK := Color(0.12, 0.08, 0.05)


# A unit broadleaf tree: a short trunk and a lumpy, slightly flattened ball of leaves; total height 1 and crown radius 1 (scale it to the
# tree's real size).
static func _make_far_mesh() -> ArrayMesh:
	var b := MeshBatch.new()
	_far_trunk(b, 0.34, 0.07)
	var centre := Vector3(0.0, 0.64, 0.0)
	var squash := Vector3(1.0, 0.44, 1.0)
	var rings := [[-0.72, 0.0], [0.0, 0.5], [0.72, 0.0]]
	var first := b.vertex_count()
	var count := 7
	var ring_start := []
	for r in 3:
		var y: float = rings[r][0]
		var radius := sqrt(1.0 - y * y)
		ring_start.append(b.vertex_count())
		for k in count:
			var a := TAU * (k + float(rings[r][1])) / count
			var jitter := 0.86 + 0.28 * Geo.hash01(r, k, 11)
			var p := centre + Vector3(cos(a) * radius * jitter, y * (0.9 + 0.2 * Geo.hash01(r, k, 13)), sin(a) * radius * jitter) * squash
			var n := Vector3(cos(a) * radius, y * 1.1, sin(a) * radius).normalized()
			b.vertex(p, n, Vector2.ZERO, _far_leaf(clampf((p.y - 0.28) / 0.72, 0.0, 1.0)))
	var top := b.vertex(centre + Vector3(0, 1.0, 0) * squash, Vector3.UP, Vector2.ZERO, _far_leaf(1.0))
	var bottom := b.vertex(centre + Vector3(0, -1.0, 0) * squash, Vector3.DOWN, Vector2.ZERO, _far_leaf(0.0))
	for k in count:
		var k2 := (k + 1) % count
		b.tri_facing(top, ring_start[2] + k, ring_start[2] + k2, Vector3.UP)
		b.quad_facing(ring_start[2] + k, ring_start[1] + k, ring_start[1] + k2, ring_start[2] + k2, Vector3(0, 0.5, 0) + b.verts[ring_start[1] + k] - centre)
		b.quad_facing(ring_start[1] + k, ring_start[0] + k, ring_start[0] + k2, ring_start[1] + k2, b.verts[ring_start[0] + k] - centre)
		b.tri_facing(bottom, ring_start[0] + k, ring_start[0] + k2, Vector3.DOWN)
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, b.to_arrays())
	return mesh


static func _far_leaf(t: float) -> Color:
	return Color(0.028, 0.05, 0.018).lerp(Color(0.082, 0.125, 0.038), t)


# A tapered four-sided trunk without caps, `height` tall.
static func _far_trunk(b: MeshBatch, height: float, radius: float) -> void:
	var base := b.vertex_count()
	for k in 4:
		var a := TAU * (k + 0.5) / 4.0
		var n := Vector3(cos(a), 0.0, sin(a))
		b.vertex(n * radius, n, Vector2.ZERO, FAR_BARK)
		b.vertex(n * radius * 0.6 + Vector3(0, height, 0), n, Vector2.ZERO, FAR_BARK)
	for k in 4:
		var k2 := (k + 1) % 4
		b.quad_facing(base + k * 2, base + k * 2 + 1, base + k2 * 2 + 1, base + k2 * 2, Vector3(cos(TAU * (k + 1.0) / 4.0), 0.0, sin(TAU * (k + 1.0) / 4.0)))


# A conifer stand-in: a trunk and a seven-sided cone, total height 1 and base radius 1.
static func _make_far_cone() -> ArrayMesh:
	var b := MeshBatch.new()
	_far_trunk(b, 0.2, 0.05)
	var base_y := 0.1
	var count := 7
	var apex := b.vertex(Vector3(0, 1.0, 0), Vector3.UP, Vector2.ZERO, Color(0.045, 0.085, 0.035))
	var ring_start := b.vertex_count()
	for k in count:
		var a := TAU * k / count
		var rad := 0.9 + 0.2 * Geo.hash01(k, 3, 17)
		var n := Vector3(cos(a), 0.55, sin(a)).normalized()
		b.vertex(Vector3(cos(a) * rad, base_y + 0.04 * Geo.hash01(k, 5, 19), sin(a) * rad), n, Vector2.ZERO, Color(0.02, 0.045, 0.02))
	var bottom := b.vertex(Vector3(0, base_y, 0), Vector3.DOWN, Vector2.ZERO, Color(0.02, 0.04, 0.02))
	for k in count:
		var k2 := (k + 1) % count
		b.tri_facing(apex, ring_start + k, ring_start + k2, Vector3(cos(TAU * (k + 0.5) / count), 0.5, sin(TAU * (k + 0.5) / count)))
		b.tri_facing(bottom, ring_start + k, ring_start + k2, Vector3.DOWN)
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, b.to_arrays())
	return mesh
