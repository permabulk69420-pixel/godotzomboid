# The trees and bushes from assets/trees/trees.glb, each turned into ONE mesh (bark and leaves in a single surface, flagged in UV2.y for
# the foliage shader) ready to be a MultiMesh. Loaded on the main thread at start-up; workers only look at the info dictionaries.
class_name TreeKit
extends RefCounted

const GLB := "res://assets/trees/trees.glb"
const JSON_PATH := "res://assets/trees/trees.json"

static var meshes: Dictionary = {}          # variant name -> ArrayMesh
static var info: Dictionary = {}            # variant name -> {kind, height, crown_radius, trunk_radius, triangles}
static var packed: Dictionary = {}          # variant name -> plain arrays (v, n, uv, c, i, uv2), for merging small ones into a chunk's mesh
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
