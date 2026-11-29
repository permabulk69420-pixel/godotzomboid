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


# A unit tree: a trunk and a squashed ball of leaves, total height 1 and crown radius 1 (scale it to the tree's real size). Plain
# vertex colours, no textures and no transparency, so a whole chunk's worth is one cheap draw call.
static func _make_far_mesh() -> ArrayMesh:
	var b := MeshBatch.new()
	b.add_box(Vector3(0, 0.15, 0), Vector3(0.06, 0.3, 0.06), 0.0, Color(0.20, 0.13, 0.08))
	# the crown: an icosphere-ish ball (two rings of five, a cap and a base), centred at 0.62, height 0.7, radius 1
	var centre := Vector3(0.0, 0.62, 0.0)
	var squash := Vector3(1.0, 0.36, 1.0)
	var ring := []
	for r in 3:
		var y: float = [-0.75, 0.0, 0.75][r]
		var radius := sqrt(1.0 - y * y)
		var pts := []
		for k in 6:
			var a := TAU * (k + 0.5 * r) / 6.0
			pts.append(centre + Vector3(cos(a) * radius, y, sin(a) * radius) * squash)
		ring.append(pts)
	var top := centre + Vector3(0, 1, 0) * squash
	var bottom := centre + Vector3(0, -1, 0) * squash
	var shade := func(p: Vector3) -> Color:
		var t := clampf((p.y - 0.3) / 0.7, 0.0, 1.0)
		return Color(0.13, 0.21, 0.06).lerp(Color(0.30, 0.38, 0.12), t)
	var add_tri := func(a: Vector3, bb: Vector3, c: Vector3) -> void:
		var n := (c - a).cross(bb - a).normalized()
		var base := b.vertex_count()
		b.vertex(a, n, Vector2.ZERO, shade.call(a))
		b.vertex(bb, n, Vector2.ZERO, shade.call(bb))
		b.vertex(c, n, Vector2.ZERO, shade.call(c))
		b.tri_facing(base, base + 1, base + 2, (a + bb + c) / 3.0 - centre)
	for k in 6:
		var k2 := (k + 1) % 6
		add_tri.call(top, ring[2][k], ring[2][k2])
		add_tri.call(ring[2][k], ring[1][k], ring[2][k2])
		add_tri.call(ring[2][k2], ring[1][k], ring[1][k2])
		add_tri.call(ring[1][k], ring[0][k], ring[1][k2])
		add_tri.call(ring[1][k2], ring[0][k], ring[0][k2])
		add_tri.call(ring[0][k], bottom, ring[0][k2])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, b.to_arrays())
	return mesh
