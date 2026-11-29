# Measures what the renderer has to draw from many places in the world: draw calls and triangles (the camera's own pass, and the total
# including shadow passes), objects, and video memory, then breaks the worst viewpoints down by what they are made of.
# Viewpoints are spread over the whole road network, looking along each road, plus a few indoors.
#
# Run (needs a display):  xvfb-run -a godot --rendering-driver opengl3 -s res://tools/measure_world.gd [-- --n=60 --size=480x270 --budget=380]
# The numbers are for this machine's software renderer: draw calls and triangle counts mean the same on the headset, but frame
# times do not, and nothing printed here is a measurement of the Quest.
extends SceneTree

var main: Node3D
var world: World
var camera: Camera3D
var views: Array = []
var results: Array = []
var index := -1
var wait := 0
var stage := "boot"
var wanted := 60
var budget_calls := 380
var breakdown_views: Array = []
var breakdown_stage := 0
var breakdown_names: Array = []
var breakdown_base := {}
var breakdown_rows: Array = []
var load_started := 0
var custom_views: Array = []
var only_views := false


func _initialize() -> void:
	var size := Vector2i(480, 270)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--view="):                       # --view=name:x,z,dx,dz  measures just this place (repeatable); with --only-views nothing else
			var parts := arg.get_slice("=", 1).split(":")
			var v := parts[1].split(",")
			custom_views.append({"name": parts[0], "p": Vector2(float(v[0]), float(v[1])), "look": Vector2(float(v[2]), float(v[3])).normalized()})
		elif arg == "--only-views":
			only_views = true
		elif arg.begins_with("--n="):
			wanted = int(arg.get_slice("=", 1))
		elif arg.begins_with("--budget="):
			budget_calls = int(arg.get_slice("=", 1))
		elif arg.begins_with("--size="):
			var v := arg.get_slice("=", 1).split("x")
			size = Vector2i(int(v[0]), int(v[1]))
	DisplayServer.window_set_size(size)
	root.size = size
	root.msaa_3d = Viewport.MSAA_DISABLED
	main = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)


func _process(_delta: float) -> bool:
	wait += 1
	if stage == "boot":
		if main.world == null or not main.world_ready:
			return false
		world = main.world
		camera = Camera3D.new()
		camera.fov = 90.0
		camera.far = 400.0
		root.add_child(camera)
		camera.current = true
		_plan_views()
		stage = "measure"
		index = 0
		_place()
		return false
	if stage == "measure":
		return _measure_step()
	return _breakdown_step()


# ---- viewpoints ----------------------------------------------------------------------------------------------------------------------

func _plan_views() -> void:
	var plan := world.plan
	views.append_array(custom_views)
	if only_views:
		return
	var candidates: Array = []
	for r: Dictionary in plan.net.roads:
		var secs: PackedVector2Array = r.sec_pos
		for k in range(2, secs.size() - 2, 22):                  # about every 66 m along each road
			var d: Vector2 = r.sec_dir[k]
			var side := 1.0 if (k / 22) % 2 == 0 else -1.0
			var p: Vector2 = secs[k] + Geo.left_of(d) * side * 1.5
			candidates.append({"name": "%s #%d s%d" % [r.kind, r.id, k], "p": p, "look": d * (1.0 if (k / 22) % 3 != 0 else -1.0)})
	# an even sample of them
	var stride := maxi(1, candidates.size() / wanted)
	for i in range(0, candidates.size(), stride):
		views.append(candidates[i])
	# a few from inside houses
	var inside := 0
	for l: Dictionary in plan.lots:
		if l.building == "" or inside >= 6 or int(l.id) % 9 != 0:
			continue
		var o: Vector2 = l.origin
		var t := Transform3D(Basis(Vector3.UP, float(l.yaw)), Vector3(o.x, float(l.h), o.y))
		var door_x: float = l.door_x
		var p3: Vector3 = t * Vector3(door_x, 0.0, -2.5)
		var look: Vector3 = (t * Vector3(door_x, 0.0, -8.0)) - p3
		views.append({"name": "inside lot %d" % l.id, "p": Vector2(p3.x, p3.z), "look": Vector2(look.x, look.z).normalized(), "indoors": true, "y": p3.y})
		inside += 1


func _place() -> void:
	var v: Dictionary = views[index]
	var p: Vector2 = v.p
	var y: float = v.get("y", world.plan.terrain.height(p.x, p.y))
	var eye := Vector3(p.x, y + 1.65, p.y)
	main.rig.global_position = Vector3(p.x, y, p.y)
	camera.global_position = eye
	var look: Vector2 = v.look
	camera.look_at(eye + Vector3(look.x, -0.08, look.y) * 20.0, Vector3.UP)
	wait = 0
	load_started = Time.get_ticks_msec()


# ---- measuring --------------------------------------------------------------------------------------------------------------------------

func _counters() -> Dictionary:
	var rid := root.get_viewport_rid()
	return {
		"calls": RenderingServer.viewport_get_render_info(rid, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME),
		"tris": RenderingServer.viewport_get_render_info(rid, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME),
		"objects": RenderingServer.viewport_get_render_info(rid, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_OBJECTS_IN_FRAME),
		"total_calls": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		"total_tris": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME),
	}


func _measure_step() -> bool:
	var v: Dictionary = views[index]
	var p: Vector2 = v.p
	if wait < 10 or not world.is_area_loaded(p, 150.0):
		return false
	var c := _counters()
	c["name"] = v.name
	c["load_ms"] = Time.get_ticks_msec() - load_started
	results.append(c)
	index += 1
	if index >= views.size():
		_report()
		return _start_breakdown()
	_place()
	return false


func _report() -> void:
	var calls: Array = []
	var tris: Array = []
	var total_calls: Array = []
	var total_tris: Array = []
	for r: Dictionary in results:
		calls.append(r.calls)
		tris.append(r.tris)
		total_calls.append(r.total_calls)
		total_tris.append(r.total_tris)
	print("\n== draw calls and triangles from %d viewpoints (software renderer; counts only)" % results.size())
	print("%-26s %6s %7s %6s %9s %9s" % ["viewpoint", "calls", "tris k", "objs", "all calls", "all tris k"])
	var order := range(results.size())
	order.sort_custom(func(a, b): return results[a].total_calls > results[b].total_calls)
	for i in mini(12, order.size()):
		var r: Dictionary = results[order[i]]
		print("%-26s %6d %7d %6d %9d %9d" % [r.name, r.calls, r.tris / 1000, r.objects, r.total_calls, r.total_tris / 1000])
	print("-- camera pass : calls median %d  p95 %d  max %d | triangles median %dk  p95 %dk  max %dk" % [_pct(calls, 0.5), _pct(calls, 0.95), _pct(calls, 1.0),
		_pct(tris, 0.5) / 1000, _pct(tris, 0.95) / 1000, _pct(tris, 1.0) / 1000])
	print("-- all passes  : calls median %d  p95 %d  max %d | triangles median %dk  p95 %dk  max %dk" % [_pct(total_calls, 0.5), _pct(total_calls, 0.95),
		_pct(total_calls, 1.0), _pct(total_tris, 0.5) / 1000, _pct(total_tris, 0.95) / 1000, _pct(total_tris, 1.0) / 1000])
	var worst: int = _pct(total_calls, 1.0)
	print("-- budget: %d draw calls (all passes). Worst viewpoint: %d  -> %s" % [budget_calls, worst, "WITHIN budget" if worst <= budget_calls else "OVER budget"])
	print("-- memory: texture %.0f MB  buffers %.0f MB  video %.0f MB | static %.0f MB" % [
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TEXTURE_MEM_USED) / 1048576.0,
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_BUFFER_MEM_USED) / 1048576.0,
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576.0,
		Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0])
	print("-- world: %d chunks resident, built %d far + %d near parts (avg %.0f ms, max %.0f ms on a worker), attach step max %.1f ms, plan %.0f ms" % [world.chunks.size(),
		world.stats.far_built, world.stats.near_built, world.stats.build_ms_total / maxf(world.stats.far_built + world.stats.near_built, 1.0),
		world.stats.build_ms_max, world.stats.attach_ms_max, world.stats.plan_ms])
	var steps := []
	for kind: String in world.step_ms_max:
		steps.append("%s %.1f" % [kind, world.step_ms_max[kind]])
	print("-- slowest main-thread attach step of each kind (ms, this machine): %s" % ", ".join(steps))
	var order_calls := range(results.size())
	order_calls.sort_custom(func(a, b): return results[a].total_calls > results[b].total_calls)
	for k in mini(3, order_calls.size()):
		breakdown_views.append(order_calls[k])


static func _pct(values: Array, q: float) -> int:
	var sorted := values.duplicate()
	sorted.sort()
	return sorted[clampi(int(ceil(q * sorted.size())) - 1, 0, sorted.size() - 1)]


# ---- what the worst views are made of ------------------------------------------------------------------------------------------------

func _start_breakdown() -> bool:
	if breakdown_views.is_empty():
		return true
	world.set_process(false)                   # stop streaming and tier changes, so the toggles below stay as set
	stage = "breakdown"
	breakdown_names = ["far", "ground", "arch", "props", "trees", "grass", "interiors", "occluders"]
	index = breakdown_views[0]
	breakdown_stage = -1
	_place()
	return false


func _group_nodes(group_name: String) -> Array:
	var out := []
	for c: Vector2i in world.chunks:
		var rec: Dictionary = world.chunks[c]
		if not rec.far_ready:
			continue
		if group_name == "far":
			out.append(rec.far_node)
		elif rec.groups.has(group_name):
			out.append(rec.groups[group_name])
	return out


func _breakdown_step() -> bool:
	if wait < 8:
		return false
	var c := _counters()
	if breakdown_stage == -1:
		breakdown_base = c
		breakdown_rows = []
	else:
		var name: String = breakdown_names[breakdown_stage]
		breakdown_rows.append("   %-10s %4d calls %6dk tris" % [name, breakdown_base.calls - c.calls, (breakdown_base.tris - c.tris) / 1000])
		for n: Node3D in _group_nodes(name):
			n.visible = true
	breakdown_stage += 1
	if breakdown_stage >= breakdown_names.size():
		print("\n== %s: %d calls, %dk tris in the camera pass; what each part contributes:" % [views[index].name, breakdown_base.calls, breakdown_base.tris / 1000])
		for row in breakdown_rows:
			print(row)
		breakdown_views.pop_front()
		if breakdown_views.is_empty():
			return true
		index = breakdown_views[0]
		breakdown_stage = -1
		_place()
		return false
	for n: Node3D in _group_nodes(breakdown_names[breakdown_stage]):
		n.visible = false
	wait = 0
	return false
