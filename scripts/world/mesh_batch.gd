# Geometry for one material, collected from many sources (road strips, terrain, whole buildings, props) so that everything in a chunk
# that shares a material becomes ONE mesh surface and so ONE draw call. Plain packed arrays only, so it is safe to fill on a worker
# thread. UV2.x carries the paint-palette index (see TintPalette and shaders/tinted.gdshader); COLOR carries the baked shading.
class_name MeshBatch
extends RefCounted

var verts := PackedVector3Array()
var normals := PackedVector3Array()
var uvs := PackedVector2Array()
var uv2s := PackedVector2Array()
var colors := PackedColorArray()
var indices := PackedInt32Array()


func is_empty() -> bool:
	return indices.is_empty()


func vertex_count() -> int:
	return verts.size()


func triangle_count() -> int:
	return indices.size() / 3


func vertex(p: Vector3, n: Vector3, uv: Vector2, color: Color = Color.WHITE, tint: int = 0, flag: float = 0.0) -> int:
	verts.append(p)
	normals.append(n)
	uvs.append(uv)
	colors.append(color)
	uv2s.append(Vector2(float(tint), flag))
	return verts.size() - 1


func tri(a: int, b: int, c: int) -> void:
	indices.append(a)
	indices.append(b)
	indices.append(c)


# Godot's front faces are clockwise seen from the front, so the geometric normal of (a, b, c) is (c - a) x (b - a). This adds the triangle
# the right way round for a face that should point along `want`.
func tri_facing(a: int, b: int, c: int, want: Vector3) -> void:
	var n := (verts[c] - verts[a]).cross(verts[b] - verts[a])
	if n.dot(want) >= 0.0:
		tri(a, b, c)
	else:
		tri(a, c, b)


func quad_facing(a: int, b: int, c: int, d: int, want: Vector3) -> void:
	tri_facing(a, b, c, want)
	tri_facing(a, c, d, want)


# A quad from four positions with one flat normal and UVs measured in metres. Corners go around the quad in order.
func add_quad(p: Array, normal: Vector3, uv: Array, color: Color = Color.WHITE, tint: int = 0, flag: float = 0.0) -> void:
	var base := verts.size()
	for i in 4:
		vertex(p[i], normal, uv[i], color, tint, flag)
	quad_facing(base, base + 1, base + 2, base + 3, normal)


# A box (all six faces) centred at `centre`, turned by `yaw` about the vertical axis, with UVs in metres on every face.
func add_box(centre: Vector3, size: Vector3, yaw: float, color: Color = Color.WHITE, tint: int = 0, bottom: bool = false) -> void:
	var basis := Basis(Vector3.UP, yaw)
	var h := size * 0.5
	var faces := [[Vector3.RIGHT, Vector3.UP, Vector3.FORWARD], [Vector3.LEFT, Vector3.UP, Vector3.BACK],
		[Vector3.BACK, Vector3.UP, Vector3.RIGHT], [Vector3.FORWARD, Vector3.UP, Vector3.LEFT], [Vector3.UP, Vector3.BACK, Vector3.RIGHT]]
	if bottom:
		faces.append([Vector3.DOWN, Vector3.FORWARD, Vector3.RIGHT])
	for f in faces:
		var n: Vector3 = f[0]
		var v: Vector3 = f[1]       # "up" of the face
		var u: Vector3 = f[2]       # "right" of the face
		var hu := h.x * absf(u.x) + h.y * absf(u.y) + h.z * absf(u.z)
		var hv := h.x * absf(v.x) + h.y * absf(v.y) + h.z * absf(v.z)
		var hn := h.x * absf(n.x) + h.y * absf(n.y) + h.z * absf(n.z)
		var c := n * hn
		var corners := [c - u * hu + v * hv, c + u * hu + v * hv, c + u * hu - v * hv, c - u * hu - v * hv]
		var uv := [Vector2(-hu, -hv), Vector2(hu, -hv), Vector2(hu, hv), Vector2(-hu, hv)]
		var world := []
		for corner: Vector3 in corners:
			world.append(centre + basis * corner)
		add_quad(world, basis * n, uv, color, tint)


# Merge a mesh (positions, normals, uvs, colours, indices as in a surface's arrays) placed by `xf`, painted with palette entry `tint`.
# The transform must be a rotation plus translation (houses are only ever turned about the vertical axis).
func append_mesh(src: Dictionary, xf: Transform3D, tint: int) -> void:
	var src_v: PackedVector3Array = src["v"]
	var count := src_v.size()
	var base := verts.size()
	verts.append_array(xf * src_v)
	normals.append_array(Transform3D(xf.basis, Vector3.ZERO) * (src["n"] as PackedVector3Array))
	uvs.append_array(src["uv"])
	colors.append_array(src["c"])
	if src.has("uv2"):
		uv2s.append_array(src["uv2"])
	else:
		var t := PackedVector2Array()
		t.resize(count)
		t.fill(Vector2(float(tint), 0.0))
		uv2s.append_array(t)
	var src_i: PackedInt32Array = src["i"]
	var n := src_i.size()
	var at := indices.size()
	indices.resize(at + n)
	for k in n:
		indices[at + k] = src_i[k] + base


# Everything in another batch, appended to this one.
func append_batch(other: MeshBatch) -> void:
	var base := verts.size()
	verts.append_array(other.verts)
	normals.append_array(other.normals)
	uvs.append_array(other.uvs)
	uv2s.append_array(other.uv2s)
	colors.append_array(other.colors)
	var at := indices.size()
	indices.resize(at + other.indices.size())
	for k in other.indices.size():
		indices[at + k] = other.indices[k] + base


# The triangles that face upwards (what you can walk on), as a flat list of corners for a collision shape.
func walkable_faces(min_up: float = 0.5) -> PackedVector3Array:
	var faces := PackedVector3Array()
	for t in range(0, indices.size(), 3):
		var a := indices[t]
		var b := indices[t + 1]
		var c := indices[t + 2]
		var n := (verts[c] - verts[a]).cross(verts[b] - verts[a])
		if n.y > min_up * n.length() and n.length() > 1e-6:
			faces.append(verts[a])
			faces.append(verts[b])
			faces.append(verts[c])
	return faces


func to_arrays() -> Array:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_INDEX] = indices
	return arrays
