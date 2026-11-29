# Takes pictures of the world from named viewpoints, for checking the look without a headset.
# Run (needs a display, e.g. xvfb-run):  godot --rendering-driver opengl3 -s res://tools/screenshots.gd [-- --only=a,b --size=960x540 --msaa=4]
# Pictures are written to shots/ in the project folder. Viewpoints are listed in _plan_shots(); add one to look at something new.
extends SceneTree

const SETTLE_FRAMES := 24

var main: Node3D
var world: World
var camera: Camera3D
var shots: Array = []
var shot_index := -1
var wait := 0
var only: PackedStringArray = []
var stage := "boot"


func _initialize() -> void:
	var size := Vector2i(960, 540)
	var msaa := Viewport.MSAA_4X
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--only="):
			only = arg.get_slice("=", 1).split(",")
		elif arg.begins_with("--size="):
			var v := arg.get_slice("=", 1).split("x")
			size = Vector2i(int(v[0]), int(v[1]))
		elif arg.begins_with("--msaa="):
			msaa = {"0": Viewport.MSAA_DISABLED, "2": Viewport.MSAA_2X, "4": Viewport.MSAA_4X, "8": Viewport.MSAA_8X}[arg.get_slice("=", 1)]
	DisplayServer.window_set_size(size)
	root.size = size
	root.msaa_3d = msaa
	main = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))


func _process(_delta: float) -> bool:
	wait += 1
	if stage == "boot":
		if main.world == null or not main.world_ready:
			return false
		world = main.world
		camera = Camera3D.new()
		camera.fov = 75.0
		camera.near = 0.05
		camera.far = 400.0
		root.add_child(camera)
		camera.current = true
		_plan_shots()
		stage = "shoot"
		shot_index = 0
		_place(shots[0])
		wait = 0
		return false
	var shot: Dictionary = shots[shot_index]
	if wait < SETTLE_FRAMES or not world.is_area_loaded(Vector2(shot.from.x, shot.from.z), 150.0):
		return false
	var image := root.get_texture().get_image()
	var path := "res://shots/%02d_%s.png" % [shot_index, shot.name]
	image.save_png(ProjectSettings.globalize_path(path))
	print("saved ", path)
	shot_index += 1
	if shot_index >= shots.size():
		return true
	_place(shots[shot_index])
	wait = 0
	return false


func _place(shot: Dictionary) -> void:
	# the player stands where the camera is too, so the world streams around it and knows when you are indoors (the fog fades there)
	main.rig.global_position = Vector3(shot.from.x, shot.from.y - 1.65, shot.from.z)
	camera.global_position = shot.from
	camera.look_at(shot.to, Vector3.UP)


func _ground(x: float, z: float) -> float:
	return world.plan.terrain.height(x, z)


func _eye(x: float, z: float, lift: float = 1.65) -> Vector3:
	return Vector3(x, _ground(x, z) + lift, z)


func _add(name: String, from: Vector3, to: Vector3) -> void:
	if only.is_empty() or name in only:
		shots.append({"name": name, "from": from, "to": to})


func _plan_shots() -> void:
	var plan := world.plan
	_add("street_start", _eye(-70, 1.5), _eye(-40, 1.5, 1.4))
	_add("street_middle", _eye(-10, -2.5), _eye(10, -8, 1.2))
	# a house near the start: from its lawn, then inside
	var lot: Dictionary = {}
	var best := 1e9
	for l: Dictionary in plan.lots:
		if l.building == "":
			continue
		var d := (l.origin as Vector2).distance_to(Vector2(-30, -25))
		if d < best:
			best = d
			lot = l
	if not lot.is_empty():
		var o: Vector2 = lot.origin
		var t := Transform3D(Basis(Vector3.UP, float(lot.yaw)), Vector3(o.x, float(lot.h), o.y))
		var door_x: float = lot.door_x
		_add("house_front", t * Vector3(door_x - 4.0, 1.65, 9.0), t * Vector3(door_x, 2.0, -3.0))
		_add("hall", t * Vector3(door_x, 1.65, -0.8), t * Vector3(door_x, 1.3, -8.0))
	_add("aerial_suburb", Vector3(-60, 70, 90), Vector3(-60, 0, -10))
	# the two-storey house: outside, the hall, the stairs, upstairs
	for l: Dictionary in plan.lots:
		if l.building == "twostorey_a":
			var o2: Vector2 = l.origin
			var t2 := Transform3D(Basis(Vector3.UP, float(l.yaw)), Vector3(o2.x, float(l.h), o2.y))
			var dx: float = l.door_x
			_add("ts_front", t2 * Vector3(dx - 5.0, 1.65, 13.0), t2 * Vector3(dx, 3.0, -3.0))
			_add("ts_hall", t2 * Vector3(dx, 1.8, -1.0), t2 * Vector3(dx, 1.5, -8.0))
			_add("ts_stairs", t2 * Vector3(6.0, 1.8, -9.0), t2 * Vector3(6.0, 3.6, -3.0))
			_add("ts_upstairs", t2 * Vector3(5.0, 4.6, -3.0), t2 * Vector3(4.6, 4.2, -9.0))
			break
