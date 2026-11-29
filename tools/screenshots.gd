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
		if shots.is_empty():
			printerr("screenshots: no viewpoint matches --only=%s" % ",".join(only))
			return true
		stage = "shoot"
		shot_index = 0
		_place(shots[0])
		wait = 0
		return false
	var shot: Dictionary = shots[shot_index]
	if shot.get("menu", false) and wait == SETTLE_FRAMES - 4:
		main.warp.open_menu()                                  # the warp list, hung in front of the player's own camera
	if wait < SETTLE_FRAMES or not world.is_area_loaded(Vector2(shot.rig.x, shot.rig.z), 150.0):
		return false
	var image := root.get_texture().get_image()
	var path := "res://shots/%02d_%s.png" % [shot_index, shot.name]
	image.save_png(ProjectSettings.globalize_path(path))
	print("saved ", path)
	if shot.get("menu", false):
		main.warp.close_menu()
		camera.current = true
	shot_index += 1
	if shot_index >= shots.size():
		return true
	_place(shots[shot_index])
	wait = 0
	return false


func _place(shot: Dictionary) -> void:
	# the player stands where the camera is too, so the world streams around it and knows when you are indoors (the fog fades there)
	var rig_at: Vector3 = shot.rig
	main.rig.global_position = Vector3(rig_at.x, rig_at.y - 1.65, rig_at.z)
	camera.global_position = shot.from
	camera.look_at(shot.to, Vector3.UP)
	main.set_hour(float(shot.get("hour", SkyCycle.HOUR_DEFAULT)))      # the time of day (the golden hour unless the view asks)
	if shot.get("menu", false):
		main.camera.current = true                             # shoot through the player's own camera, with the menu in front of it


func _ground(x: float, z: float) -> float:
	return world.plan.terrain.height(x, z)


func _eye(x: float, z: float, lift: float = 1.65) -> Vector3:
	return Vector3(x, _ground(x, z) + lift, z)


# `rig` (optional) is where the player stands if not at the camera: look at far-away parts of the world as they are drawn from a distance.
func _add(name: String, from: Vector3, to: Vector3, rig: Variant = null) -> void:
	if only.is_empty() or name in only:
		shots.append({"name": name, "from": from, "to": to, "rig": rig if rig != null else from})


# A view at a given hour of the day (see scripts/sky_cycle.gd).
func _add_hour(name: String, hour: float, from: Vector3, to: Vector3) -> void:
	if only.is_empty() or name in only:
		shots.append({"name": name, "from": from, "to": to, "rig": from, "hour": hour})


# The warp menu, as the player sees it from the ground at (x, z) looking east.
func _add_menu(name: String, x: float, z: float) -> void:
	if only.is_empty() or name in only:
		var at := _eye(x, z)
		shots.append({"name": name, "from": at, "to": at + Vector3(1.0, 0.0, 0.0), "rig": at, "menu": true})


# A view of the nth prop of a kind, from `dist` metres in front of it, `lift` metres above the ground there.
func _add_at_prop(name: String, kind: String, nth: int, dist: float, lift: float, look_up: float = 1.0) -> void:
	var count := 0
	for p: Dictionary in world.plan.props:
		if p.k != kind:
			continue
		if count == nth:
			var pos: Vector3 = p.p
			var fwd := Vector3(sin(float(p.y)), 0.0, cos(float(p.y)))
			var from := pos + fwd * dist
			from.y = _ground(from.x, from.z) + lift
			_add(name, from, pos + Vector3(0.0, look_up, 0.0))
			return
		count += 1


# A view across a pond (or the lake) from its bank: standing `back` metres beyond the water's reach on the given bearing, looking at the middle.
func _add_water_view(name: String, water_id: String, bearing_deg: float, back: float, lift: float, look_up: float = 0.0) -> void:
	for w: Dictionary in world.plan.waters:
		if w.id != water_id:
			continue
		var c: Vector2 = w.c
		var q := c + Vector2.from_angle(deg_to_rad(bearing_deg)) * (float(w.r) * 0.7 + back)
		_add(name, Vector3(q.x, _ground(q.x, q.y) + lift, q.y), Vector3(c.x, float(w.level) + look_up, c.y))


# A view of the first wild rock, log or stump of a kind found within `radius` metres of a point, from `dist` metres away, `lift` above the ground.
func _add_wild_prop(name: String, kind: String, around: Vector2, radius: float, dist: float, lift: float, look_up: float = 0.3) -> void:
	var builder := ChunkBuilder.new(world.plan)
	var best: Dictionary = {}
	var best_d := INF
	for w: Dictionary in builder.wild_props_in(Rect2(around - Vector2(radius, radius), Vector2(radius, radius) * 2.0)):
		var d := Vector2((w.pos as Vector3).x, (w.pos as Vector3).z).distance_to(around)
		if w.kind == kind and d < best_d:
			best = w
			best_d = d
	if best.is_empty():
		return
	var pos: Vector3 = best.pos
	var from := pos + Vector3(sin(0.7), 0.0, cos(0.7)) * dist
	from.y = _ground(from.x, from.z) + lift
	_add(name, from, pos + Vector3(0.0, look_up, 0.0))


# A view from just inside the front door of the nth building of a kind, looking into it, and one from outside.
func _add_building(name: String, key: String, nth: int, inside: Vector3, look: Vector3, outside: Vector3 = Vector3.ZERO, look_out: Vector3 = Vector3.ZERO) -> void:
	var count := 0
	for l: Dictionary in world.plan.lots:
		if l.building != key:
			continue
		if count == nth:
			var o: Vector2 = l.origin
			var t := Transform3D(Basis(Vector3.UP, float(l.yaw)), Vector3(o.x, float(l.h), o.y))
			var dx: float = l.door_x
			_add(name + "_in", t * (inside + Vector3(dx, 0.0, 0.0)), t * (look + Vector3(dx, 0.0, 0.0)))
			if outside != Vector3.ZERO:
				_add(name + "_out", t * (outside + Vector3(dx, 0.0, 0.0)), t * (look_out + Vector3(dx, 0.0, 0.0)))
			return
		count += 1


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
	# the wider world
	_add("bridge_main", _eye(212, -9), _eye(262, -10, 1.0))
	_add("creek", _eye(228, 14, 1.7), _eye(242, -8, 0.5))
	_add("bridge_mill", _eye(205, 213), _eye(258, 210, 0.5))
	_add("bridge_ridge", _eye(232, -160), _eye(284, -161, 0.5))
	_add("lake", _eye(330, -300, 2.5), _eye(400, -400, 0.0))
	_add("hill_view", _eye(-70, -150), _eye(-78, -330, 8.0))
	_add("church_hill", _eye(-70, -300), _eye(-84, -400, 4.0))
	_add("estates", _eye(-400, -430, 3.0), _eye(-470, -490, 3.0))
	_add("far_vista_east", _eye(100, 0, 8.0), _eye(400, -20, 6.0))
	_add("far_vista_south", _eye(-60, 160, 8.0), _eye(-60, 400, 4.0))
	_add("industrial", _eye(340, 280), _eye(340, 420, 1.5))
	_add("aerial_world", Vector3(40, 380, 320), Vector3(40, 0, -60))
	# buildings: from inside the door, and from the street
	_add_building("b_diner", "diner_a", 0, Vector3(0.0, 1.65, -1.2), Vector3(3.0, 1.2, -7.0), Vector3(-3.0, 1.65, 12.0), Vector3(0.0, 2.0, -2.0))
	_add_building("b_shop", "shop_a", 0, Vector3(0.0, 1.65, -1.2), Vector3(0.0, 1.2, -9.0), Vector3(-6.0, 1.65, 14.0), Vector3(0.0, 2.5, -2.0))
	_add_building("b_school", "school_a", 0, Vector3(0.0, 1.65, -1.2), Vector3(0.0, 1.4, -8.0), Vector3(-8.0, 1.65, 24.0), Vector3(0.0, 2.0, -2.0))
	_add_building("b_market", "supermarket_a", 0, Vector3(0.0, 1.65, -1.2), Vector3(0.0, 1.4, -12.0), Vector3(-10.0, 1.65, 30.0), Vector3(0.0, 2.5, -2.0))
	_add_building("b_church", "church_a", 0, Vector3(0.0, 1.65, -1.0), Vector3(0.0, 2.0, -14.0), Vector3(-6.0, 1.65, 16.0), Vector3(0.0, 8.0, -4.0))
	_add_building("b_warehouse", "warehouse_a", 0, Vector3(-9.0, 1.65, -1.2), Vector3(-5.0, 1.6, -12.0), Vector3(-10.0, 1.65, 24.0), Vector3(-5.0, 2.5, -2.0))
	_add_building("b_apartment", "apartment_a", 0, Vector3(0.0, 1.65, -1.2), Vector3(0.0, 1.4, -8.0), Vector3(-10.0, 1.65, 20.0), Vector3(0.0, 6.0, -2.0))
	_add_building("b_barn", "barn_a", 0, Vector3(0.0, 1.65, -1.5), Vector3(0.0, 1.6, -14.0), Vector3(-8.0, 1.65, 20.0), Vector3(0.0, 3.0, -2.0))
	_add_building("b_cabin", "cabin_a", 0, Vector3(0.0, 1.65, -1.2), Vector3(0.0, 1.2, -5.0), Vector3(-5.0, 1.65, 12.0), Vector3(0.0, 2.0, -2.0))
	_add_building("b_bungalow", "bungalow_a", 0, Vector3(0.0, 1.65, -1.2), Vector3(0.0, 1.4, -7.0), Vector3(-6.0, 1.65, 14.0), Vector3(0.0, 2.0, -2.0))
	_add_building("b_townhall", "town_hall_a", 0, Vector3(0.0, 1.65, -1.5), Vector3(0.0, 1.8, -8.0), Vector3(-9.0, 1.65, 30.0), Vector3(0.0, 5.0, -2.0))
	_add_building("b_firestation", "fire_station_a", 0, Vector3(3.3, 1.65, -1.5), Vector3(3.3, 2.0, -12.0), Vector3(-8.0, 1.65, 22.0), Vector3(4.0, 3.0, -2.0))
	_add_building("b_petrol", "petrol_a", 0, Vector3(0.0, 1.65, -1.2), Vector3(0.0, 1.4, -5.0), Vector3(-8.0, 1.65, 22.0), Vector3(2.0, 2.0, -6.0))
	# props
	_add_at_prop("prop_stop", "stop_sign", 5, 9.0, 1.7, 2.0)
	_add_at_prop("prop_light", "traffic_light", 1, 12.0, 1.7, 3.0)
	_add_at_prop("prop_pole", "utility_pole", 6, 16.0, 1.7, 6.0)
	_add_at_prop("prop_mailbox", "mailbox", 10, 6.0, 1.7, 1.0)
	_add_at_prop("prop_swing", "swing_set", 0, 10.0, 1.7, 1.2)
	_add_at_prop("prop_container", "container", 3, 14.0, 1.7, 1.5)
	_add_at_prop("prop_grave", "tombstone_a", 4, 8.0, 1.7, 0.6)
	_add_at_prop("prop_silo", "silo", 1, 30.0, 1.7, 7.0)
	_add_at_prop("prop_tower", "water_tower", 0, 60.0, 1.7, 15.0)
	_add_at_prop("prop_bus", "bus_stop", 1, 9.0, 1.7, 1.2)
	_add_at_prop("prop_dumpster", "dumpster", 2, 9.0, 1.7, 0.8)
	_add_at_prop("prop_hay", "hay_bale", 0, 5.0, 1.5, 0.6)
	_add_menu("warp_menu", 190.0, 0.0)
	for hh: Array in [[6.5, "sunrise"], [10.0, "morning"], [13.0, "noon"], [20.0, "dusk"], [23.0, "night"]]:
		_add_hour("hour_" + String(hh[1]), float(hh[0]), _eye(-70, 1.5), _eye(-40, 1.5, 1.4))
		_add_hour("hourD_" + String(hh[1]), float(hh[0]), _eye(318, -14, 1.7), _eye(372, -20, 2.2))
	_add_water_view("pond_park", "park_pond", 200.0, 6.0, 1.7, 0.2)
	_add_water_view("pond_park2", "park_pond", 100.0, 12.0, 1.7, 0.3)
	_add_water_view("pond_farm", "farm_pond", 120.0, 6.0, 1.7, 0.2)
	_add_water_view("pond_woods", "woods_pond", 30.0, 5.0, 1.7, 0.2)
	_add_water_view("pond_hill", "hill_pond", 300.0, 6.0, 1.7, 0.2)
	_add_wild_prop("prop_log", "log", Vector2(-480.0, 100.0), 150.0, 5.0, 1.5)
	_add_wild_prop("prop_stump", "stump", Vector2(-480.0, 100.0), 150.0, 4.0, 1.4)
	_add_wild_prop("prop_rock", "rock_b", Vector2(-340.0, -300.0), 200.0, 6.0, 1.5)
	# road markings
	_add("marks_main", _eye(300, -22, 1.7), _eye(340, -22, 0.6))
	_add("marks_wedge", _eye(318, -8, 3.5), _eye(318, -22, 0.0))
	_add("marks_junction", _eye(-60, -176, 1.7), _eye(-70, -166, 0.4))
	_add("marks_arterial", _eye(20, -166, 1.7), _eye(80, -166, 0.6))
	# hillside junctions (the ground must follow the road surface)
	_add("junction_hill", _eye(-300, -250, 2.5), _eye(-327, -271, 0.5))
	_add("junction_hill2", _eye(-355, -300, 2.5), _eye(-340, -301, 0.5))
	_add("junction_east", _eye(430, 50, 2.5), _eye(452, 70, 0.5))
	_add("fields", _eye(-250, 300, 6.0), _eye(-330, 400, 0.0))
	_add("fields_aerial", Vector3(-300, 90, 240), Vector3(-300, 0, 400))
	_add("woods_floor", _eye(-500, 100, 1.7), _eye(-470, 120, 0.2))
	# the new districts: downtown, strip, industrial, school, church, farm, lake cabins
	_add("downtown_main", _eye(318, -14, 1.7), _eye(372, -20, 2.2))
	_add("downtown_street", _eye(300, -60, 1.7), _eye(300, 0, 2.5))
	_add("strip_front", _eye(440, 20, 1.7), _eye(500, 60, 2.0))
	_add("industrial_yard", _eye(350, 330, 1.7), _eye(420, 345, 3.0))
	_add("school_front", _eye(380, -120, 1.7), _eye(400, -90, 3.0))
	_add("church_hill2", _eye(-80, -380), _eye(-86, -440, 6.0))
	_add("farm_barn", _eye(-345, 330, 1.7), _eye(-380, 372, 4.0))
	_add("lake_cabins", _eye(484, -290, 1.7), _eye(470, -340, 2.5))
	# woodland and meadows
	_add("woods_conifer", _eye(-150, -560), _eye(-215, -520, 5.0))
	_add("woods_mixed", _eye(-500, 100), _eye(-430, 130, 4.0))
	_add("woods_lake", _eye(330, -230), _eye(380, -300, 3.0))
	_add("meadow", _eye(-300, 380), _eye(-240, 330, 3.0))
	_add("park_meadow", _eye(190, 0), _eye(200, 60, 3.0))
	_add("woods_far", _eye(-380, 40, 20.0), _eye(-560, 140, 6.0))
	# the same woods seen only as far-away stand-ins (the player is 200 m behind the camera), and the same from close by
	_add("dbg_far_woods", _eye(-280, 120, 22.0), _eye(-520, 90, 2.0), _eye(-60, 120))
	_add("dbg_near_woods", _eye(-280, 120, 22.0), _eye(-520, 90, 2.0))
