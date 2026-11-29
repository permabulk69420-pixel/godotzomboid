# Small shared vegetation meshes that are not in trees.glb: the grass clump (three crossed cards), made once at start-up.
class_name VegKit
extends RefCounted

static var grass_mesh: ArrayMesh
static var _made := false


static func make() -> void:
	if _made:
		return
	_made = true
	var b := MeshBatch.new()
	var size := 0.8
	for k in 3:                                                    # three cards crossed like a star
		var a := PI * k / 3.0
		var d := Vector3(cos(a), 0.0, sin(a)) * size * 0.5
		var corners := [-d + Vector3.UP * size, d + Vector3.UP * size, d, -d]
		var uvs := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
		var shades := [1.0, 1.0, 0.55, 0.55]
		var base := b.vertex_count()
		for i in 4:
			b.vertex(corners[i], Vector3.UP, uvs[i], Color(shades[i], shades[i], shades[i]), 0, 1.0)
		b.tri(base, base + 1, base + 2)
		b.tri(base, base + 2, base + 3)
	grass_mesh = ArrayMesh.new()
	grass_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, b.to_arrays())
