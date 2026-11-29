# Fast travel: the places list is sensible, the menu works, and a warp puts the player down at the place, looking the way it says, standing on
# real ground, not inside anything, with the world built round them. Runs the streaming world with no screen, like world_stream.
# Run with  godot --headless -s res://tests/warp.gd   (CI also fails the build on any SCRIPT ERROR in the output)
extends SceneTree

const IDS := ["downtown", "church", "the_lake", "farm_pond", "estates", "industrial", "woods_pond", "start"]
const SOLID_LAYER := 1
const WALK_LAYER := 2

var world: World
var rig: Node3D
var camera: Camera3D
var warp: Warp
var stage := "load"
var index := -1
var failures := 0
var started := 0
var waited := 0.0
var settle := 0
var arrived_count := 0


func _initialize() -> void:
	rig = Node3D.new()
	rig.name = "Rig"
	rig.position = Vector3(-70.0, 0.0, 1.5)
	rig.rotation.y = -PI * 0.5
	root.add_child(rig)
	camera = Camera3D.new()
	camera.position = Vector3(0.0, 1.62, 0.0)
	rig.add_child(camera)
	world = World.new(1)
	world.focus = camera
	root.add_child(world)
	warp = Warp.new(world, rig, camera)
	root.add_child(warp)
	warp.arrived.connect(func(_p: Dictionary) -> void: arrived_count += 1)
	started = Time.get_ticks_msec()


func check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", what)


func _process(delta: float) -> bool:
	if (Time.get_ticks_msec() - started) / 1000.0 > 240.0:
		check(false, "timed out in stage '%s'" % stage)
		return _finish()
	match stage:
		"load":
			if world.is_ready() and world.is_area_loaded(Vector2(-70.0, 1.5), 60.0):
				_check_places()
				_check_menu()
				stage = "next"
		"next":
			index += 1
			if index >= IDS.size():
				return _finish()
			check(warp.warp_to(IDS[index]), "warp_to('%s') starts" % IDS[index])
			check(not warp.warp_to("downtown"), "a second warp cannot start while one is under way")
			waited = 0.0
			stage = "warping"
		"warping":
			waited += delta
			if not warp.busy:
				settle = 3
				stage = "settle"
	return false


func _physics_process(_delta: float) -> bool:
	if stage == "settle":
		settle -= 1
		if settle <= 0:
			_check_arrival(IDS[index])
			stage = "next"
	return false


func _check_places() -> void:
	var plan := world.plan
	check(plan.places.size() >= 20, "the plan has a good list of places (%d)" % plan.places.size())
	var ids := {}
	var kinds := {}
	for p: Dictionary in plan.places:
		check(not ids.has(p.id), "place ids are unique ('%s')" % p.id)
		ids[p.id] = true
		kinds[p.kind] = true
		var pos: Vector2 = p.pos
		check(absf(pos.x) < WorldPlan.HALF - 10.0 and absf(pos.y) < WorldPlan.HALF - 10.0, "'%s' is inside the world" % p.id)
		check(not plan.occ.has(pos.x, pos.y, OccGrid.BUILDING | OccGrid.WATER), "'%s' is not on a building or in water" % p.id)
		check(not plan.is_underwater(pos.x, pos.y, plan.terrain.height(pos.x, pos.y), 0.0), "'%s' is dry" % p.id)
		check(absf((p.facing as Vector2).length() - 1.0) < 0.01, "'%s' has a unit facing" % p.id)
		check(is_finite(float(p.y)), "'%s' has a height" % p.id)
	for id in IDS:
		check(ids.has(id), "the place '%s' exists" % id)
	for kind in ["start", "district", "landmark", "water", "feature"]:
		check(kinds.has(kind), "there are places of kind '%s'" % kind)
	check(plan.nearest_place(Vector2(330.0, -20.0)).get("id", "") == "downtown", "the nearest place to downtown's anchor is downtown")
	check(plan.places_of_kind("water").size() == plan.waters.size(), "every lake and pond is a place")
	print("world_warp: %d places (%d kinds)" % [plan.places.size(), kinds.size()])


func _check_menu() -> void:
	check(not warp.menu_open, "the menu starts closed")
	warp.open_menu()
	check(warp.menu_open, "the menu opens")
	var first := warp.menu_text()
	check(first.contains("WARP") and first.contains(String(world.plan.places[0].name)), "the menu lists the first place")
	warp.move_selection(1)
	check(warp.index == 1 and warp.menu_text() != first, "the selection moves")
	warp.move_selection(-2)
	check(warp.index == world.plan.places.size() - 1, "the selection wraps round")
	warp.index = 0
	warp.close_menu()
	check(not warp.menu_open, "the menu closes")
	check(not warp.warp_to("no_such_place"), "an unknown place is refused")
	# going through the menu: highlight a place, confirm, and the warp starts
	warp.open_menu()
	for i in world.plan.places.size():
		if world.plan.places[i].id == IDS[0]:
			warp.index = i
	warp.confirm()
	check(warp.busy and not warp.menu_open, "confirming in the menu starts the warp and closes the menu")
	warp.state = Warp.IDLE                          # let this one go; the loop below warps for real
	warp.busy = false
	warp._fade.visible = false


func _check_arrival(id: String) -> void:
	var plan := world.plan
	var place := plan.place_by_id(id)
	var here := Vector2(camera.global_position.x, camera.global_position.z)
	var dist := here.distance_to(place.pos)
	check(dist <= 4.6, "'%s': you arrive at its standing spot (%.1f m off)" % [id, dist])
	var fwd := -camera.global_basis.z
	var look := Vector2(fwd.x, fwd.z).normalized()
	check(look.dot(place.facing) > 0.97, "'%s': you are looking the way it says (dot %.3f)" % [id, look.dot(place.facing)])
	var space := root.get_world_3d().direct_space_state
	var feet := rig.global_position
	var ray := space.intersect_ray(PhysicsRayQueryParameters3D.create(feet + Vector3(0.0, 0.45, 0.0), feet + Vector3(0.0, -0.8, 0.0), WALK_LAYER))
	check(not ray.is_empty(), "'%s': there is floor under your feet" % id)
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.28
	capsule.height = 1.6
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = capsule
	q.transform = Transform3D(Basis(), feet + Vector3(0.0, 0.3 + 0.8, 0.0))
	q.collision_mask = SOLID_LAYER
	check(space.intersect_shape(q, 1).is_empty(), "'%s': you are not inside anything" % id)
	check(world.is_ground_ready(place.pos, 40.0, 100.0), "'%s': the ground round you is built" % id)
	print("world_warp: %-10s arrived %.1f m from the spot after %.1f s, on %s" % [id, dist, waited, plan.surface_at(here.x, here.y)])


func _finish() -> bool:
	check(arrived_count == IDS.size(), "every warp announced its arrival (%d of %d)" % [arrived_count, IDS.size()])
	if failures == 0:
		print("world_warp: all good")
	quit(1 if failures > 0 else 0)
	return true
