# Every prop model must be right way out: a prism built the wrong way round (as the logs and hay bales once were) is culled where it should show
# and shows its inside where it should not. The signed volume of a closed surface (the divergence theorem) is positive when its faces point
# outward; the props are built on the ground plane, so even those left open underneath keep the right sign. Thin sheets (a slide) come out near zero.
# Run with  godot --headless -s res://tests/model_faces.gd
extends SceneTree

const GLB := "res://assets/props/props.glb"
const MIN_RATIO := -0.02              # volume / bounding-box volume must not be below this


func _volume(mi: MeshInstance3D) -> float:
	var total := 0.0
	for s in mi.mesh.get_surface_count():
		var arrays := mi.mesh.surface_get_arrays(s)
		var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		for i in range(0, idx.size(), 3):
			total += v[idx[i]].dot(v[idx[i + 2]].cross(v[idx[i + 1]])) / 6.0
	return total


func _initialize() -> void:
	var failures := 0
	var scene := load(GLB) as PackedScene
	var root: Node = scene.instantiate()
	var count := 0
	for node in root.find_children("prop_*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		var volume := _volume(mi)
		var box := mi.mesh.get_aabb().get_volume()
		count += 1
		if box > 0.05 and volume / box < MIN_RATIO:
			failures += 1
			printerr("FAIL: %s is inside out (volume %.3f in a bounding box of %.3f)" % [mi.name, volume, box])
	print("model_faces: %d props checked" % count)
	if count < 30:
		failures += 1
		printerr("FAIL: only %d props found in %s" % [count, GLB])
	if failures == 0:
		print("model_faces: all good")
	quit(1 if failures > 0 else 0)
