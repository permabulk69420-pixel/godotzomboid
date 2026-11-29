# A test bench for the road geometry: builds a small network with every kind of junction, meshes it with plain colours per surface,
# and saves pictures (an overview from above and close-ups) to shots/road_lab_*.png.
# Run (needs a display):  xvfb-run -a godot --rendering-driver opengl3 -s res://tools/road_lab.gd
extends SceneTree

const COLOURS := {"asphalt": Color(0.22, 0.22, 0.24), "asphalt_marked": Color(0.30, 0.30, 0.36), "concrete": Color(0.85, 0.82, 0.75),
	"lawn": Color(0.25, 0.55, 0.2), "paving": Color(0.8, 0.6, 0.5), "gravel": Color(0.55, 0.45, 0.3), "dirt": Color(0.4, 0.28, 0.18)}

var net: RoadNet
var shots: Array = []
var shot_index := -1
var wait := 0
var cam: Camera3D


func _initialize() -> void:
	DisplayServer.window_set_size(Vector2i(960, 540))
	root.size = Vector2i(960, 540)
	root.msaa_3d = Viewport.MSAA_4X
	net = _build_network()
	var batches := {}
	var count := 0
	for r: Dictionary in net.roads:
		net.emit_road(batches, r.id, 0, (r.sec_s as PackedFloat32Array).size() - 1)
	for n: Dictionary in net.nodes:
		net.emit_node(batches, n.id)
	var tris := 0
	for key: String in batches:
		var b: MeshBatch = batches[key]
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, b.to_arrays())
		var mat := StandardMaterial3D.new()
		mat.vertex_color_use_as_albedo = true
		mat.albedo_color = COLOURS.get(key, Color.MAGENTA)
		mat.roughness = 0.9
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = mat
		root.add_child(mi)
		tris += b.triangle_count()
	print("road lab: %d roads, %d nodes, %d triangles in %d batches" % [net.roads.size(), net.nodes.size(), tris, batches.size()])
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-55, -50, 0)
	root.add_child(light)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.5, 0.6, 0.75)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.55, 0.55)
	var we := WorldEnvironment.new()
	we.environment = env
	root.add_child(we)
	cam = Camera3D.new()
	cam.fov = 45.0
	cam.far = 2000.0
	root.add_child(cam)
	cam.current = true
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))
	shots = [["overview", Vector3(0, 330, 20), Vector3(0, 0, 0)],
		["crossroads", Vector3(40, 70, 14), Vector3(40, 0, 0)],
		["t_junction", Vector3(-40, 60, 32), Vector3(-40, 0, 12)],
		["cul_de_sac", Vector3(0, 80, -85), Vector3(0, 0, -78)],
		["y_junction", Vector3(40, 70, -48), Vector3(40, 0, -60)],
		["alley", Vector3(-90, 60, 56), Vector3(-90, 0, 40)],
		["low_angle", Vector3(30, 5.0, 28), Vector3(40, 0.5, 5)]]


func _process(_d: float) -> bool:
	wait += 1
	if shot_index == -1:
		if wait < 3:
			return false
		shot_index = 0
		_place()
		wait = 0
		return false
	if wait < 4:
		return false
	var image := root.get_texture().get_image()
	image.save_png(ProjectSettings.globalize_path("res://shots/road_lab_%s.png" % shots[shot_index][0]))
	shot_index += 1
	if shot_index >= shots.size():
		return true
	_place()
	wait = 0
	return false


func _place() -> void:
	var s: Array = shots[shot_index]
	cam.position = s[1]
	cam.look_at(s[2], Vector3(0, 0, -1) if (s[1] as Vector3).y > 20.0 else Vector3.UP)


func _build_network() -> RoadNet:
	var n := RoadNet.new()
	# the collector running west-east, with a gentle bend
	var coll := n.add_road("collector", PackedVector2Array([Vector2(-140, 6), Vector2(-100, 4), Vector2(-40, 0), Vector2(40, 0), Vector2(100, -5), Vector2(150, -6)]))
	# split at x = 40 for a crossroads, x = 0 for the cul-de-sac, x = -40 for a T-junction from the south
	var s_cross := _s_at_x(n, coll, 40.0)
	var cross := n.split_road(coll, s_cross)
	var coll_b: int = n.nodes[cross].edges[1].road
	var s_cul := _s_at_x(n, coll, 0.0)
	var cul := n.split_road(coll, s_cul)
	var s_t := _s_at_x(n, coll, -40.0)
	var tj := n.split_road(coll, s_t)
	var cp: Vector2 = n.nodes[cross].pos
	n.add_road("local", PackedVector2Array([cp, cp + Vector2(0, -25), cp + Vector2(0, -50), Vector2(40, -62)]), cross)
	# a y-junction on that northern road at z = -60
	var north_id: int = n.roads.size() - 1
	var yj: int = n.roads[north_id].b
	var yp: Vector2 = n.nodes[yj].pos
	n.add_road("local", PackedVector2Array([yp, yp + Vector2(-8, -17), yp + Vector2(-26, -40), yp + Vector2(-70, -60)]), yj, -1)
	n.add_road("local", PackedVector2Array([yp, yp + Vector2(8, -17), yp + Vector2(26, -42), yp + Vector2(40, -70)]), yj, -1)
	n.add_road("local", PackedVector2Array([cp, cp + Vector2(0, 25), cp + Vector2(0, 60), cp + Vector2(4, 105)]), cross)
	# cul-de-sac to the north at x = 0
	var culp: Vector2 = n.nodes[cul].pos
	n.add_road("local", PackedVector2Array([culp, culp + Vector2(0, -22), culp + Vector2(0, -55), culp + Vector2(0, -80)]), cul)
	# T junction from the south at x = -40, a curvy one
	var tp: Vector2 = n.nodes[tj].pos
	var south := n.add_road("local", PackedVector2Array([tp, tp + Vector2(0, 22), tp + Vector2(-14, 55), tp + Vector2(-35, 85), tp + Vector2(-80, 110)]), tj)
	# an alley off that south road
	var alley_node := n.split_road(south, 60.0)
	var ap: Vector2 = n.nodes[alley_node].pos
	n.add_road("alley", PackedVector2Array([ap, ap + Vector2(-14, 0), ap + Vector2(-40, -4), ap + Vector2(-70, -8)]), alley_node, -1, {"end_style_b": "cap"})
	# a service road meeting the collector's east end, a lane at the far end
	var s_east := _s_at_x(n, coll_b, 100.0)
	var east := n.split_road(coll_b, s_east)
	var ep: Vector2 = n.nodes[east].pos
	n.add_road("service", PackedVector2Array([ep, ep + Vector2(0, 22), ep + Vector2(0, 60)]), east)
	n.finish(func(p: Vector2) -> float: return sin(p.x * 0.02) * 2.0 + cos(p.y * 0.03) * 1.5)
	return n


func _s_at_x(n: RoadNet, rid: int, x: float) -> float:
	var r: Dictionary = n.roads[rid]
	for i in range(1, r.pts.size()):
		if (r.pts[i - 1].x - x) * (r.pts[i].x - x) <= 0.0 and r.pts[i].x != r.pts[i - 1].x:
			var t: float = (x - r.pts[i - 1].x) / (r.pts[i].x - r.pts[i - 1].x)
			return lerpf(r.cum[i - 1], r.cum[i], t)
	return r.len * 0.5
