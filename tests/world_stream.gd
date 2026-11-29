# Runs the streaming world with no screen: it plans, prepares, loads the chunks around a point, and must (1) be ready in reasonable time,
# (2) have real collision where the player will stand (a ray down finds the ground or a floor, a ray sideways finds the walls of the
# buildings), (3) follow the player when they jump somewhere else, freeing what they left behind and keeping the number of chunks bounded.
# Run with  godot --headless -s res://tests/world_stream.gd   (CI also fails the build on any SCRIPT ERROR in the output)
extends SceneTree

const SOLID_LAYER := 1
const WALK_LAYER := 2
const START := Vector2(-70.0, 1.5)
const JUMPS := [Vector2(330.0, -20.0), Vector2(388.0, -100.0), Vector2(-420.0, -430.0), Vector2(485.0, 100.0), Vector2(355.0, 335.0), Vector2(-335.0, 335.0)]

var world: World
var focus: Node3D
var stage := "load"
var jump_index := -1
var started := 0
var failures := 0
var ray_checked := false
var max_chunks := 0
var lake_start := Vector2.ZERO       # a dry point on the lake shore, set once the plan exists


func _initialize() -> void:
	focus = Node3D.new()
	focus.name = "Focus"
	root.add_child(focus)
	focus.position = Vector3(START.x, 0.0, START.y)
	world = World.new(1)
	world.focus = focus
	root.add_child(world)
	started = Time.get_ticks_msec()
	lake_start = Vector2(536.0, -330.0)               # overwritten from the plan as soon as it is ready (see _process)


func check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", what)


func _elapsed() -> float:
	return (Time.get_ticks_msec() - started) / 1000.0


func _process(_delta: float) -> bool:
	max_chunks = maxi(max_chunks, world.chunks.size())
	if _elapsed() > 240.0:
		check(false, "timed out in stage '%s' after 240 s" % stage)
		return _finish()
	match stage:
		"load":
			if world.is_ready() and world.is_area_loaded(START, 60.0):
				print("world_stream: ready after %.1f s with %d chunks (plan %d ms, kits %d ms)" % [_elapsed(), world.chunks.size(), world.stats.plan_ms, world.stats.kits_ms])
				check(world.chunks.size() >= 15, "a good number of chunks around the start (%d)" % world.chunks.size())
				lake_start = _find_shore()
				stage = "rays"
		"lake_jump":
			if world.is_area_loaded(lake_start, 60.0):
				stage = "lake_walk"
		"jump":
			var target: Vector2 = JUMPS[jump_index]
			if world.is_area_loaded(target, 60.0):
				var d := Vector2(START.x, START.y).distance_to(target)
				print("world_stream: jumped %.0f m to %s, %d chunks now (freed %d so far)" % [d, target, world.chunks.size(), world.stats.freed])
				check(world.chunks.size() <= 170, "the number of chunks stays bounded (%d)" % world.chunks.size())
				check(world.stats.freed > 0, "chunks left behind are freed")
				stage = "rays"
	return false


func _physics_process(_delta: float) -> bool:
	if stage == "lake_walk":
		_walk_into_the_lake()
		return _finish()
	if stage != "rays":
		return false
	var at: Vector2 = START if jump_index < 0 else JUMPS[jump_index]
	_check_collision(at)
	jump_index += 1
	if jump_index >= JUMPS.size():
		stage = "lake_jump"
		focus.position = Vector3(lake_start.x, world.plan.terrain.height(lake_start.x, lake_start.y), lake_start.y)
		return false
	stage = "jump"
	var target: Vector2 = JUMPS[jump_index]
	focus.position = Vector3(target.x, world.plan.terrain.height(target.x, target.y), target.y)
	return false


func _ray(from: Vector3, to: Vector3, mask: int) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, to, mask)
	return root.get_world_3d().direct_space_state.intersect_ray(q)


# Is a building within about 2.5 m of this point (its floors may stick out a little past what the 2 m occupancy grid marks)?
func _near_building(plan: WorldPlan, p: Vector2) -> bool:
	for d: Vector2 in [Vector2.ZERO, Vector2(2.5, 0), Vector2(-2.5, 0), Vector2(0, 2.5), Vector2(0, -2.5), Vector2(1.8, 1.8), Vector2(-1.8, -1.8), Vector2(1.8, -1.8), Vector2(-1.8, 1.8)]:
		if plan.occ.has(p.x + d.x, p.y + d.y, OccGrid.BUILDING):
			return true
	return false


# Around `at`: rays down must find ground, and rays at the sides of nearby buildings must find walls.
func _check_collision(at: Vector2) -> void:
	var plan := world.plan
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var misses := 0
	var off := 0
	var samples := 40
	for i in samples:
		var p := at + Vector2(rng.randf_range(-45.0, 45.0), rng.randf_range(-45.0, 45.0))
		var hit := _ray(Vector3(p.x, 120.0, p.y), Vector3(p.x, -60.0, p.y), WALK_LAYER)
		if _near_building(plan, p) or plan.creek_distance(p) < float(plan.creek.half) + 6.0:
			continue                                    # over a building the first thing a ray finds is its top floor; over the creek, a bridge
		if hit.is_empty():
			misses += 1
			continue
		var want := plan.terrain.height(p.x, p.y)
		var y: float = hit.position.y
		if y < want - 0.25 or y > want + 0.6:         # roads sit 10 cm above their bed, drives and paths a few cm more
			off += 1
			var owner_name := ""
			var node: Node = hit.collider
			while node != null and owner_name.length() < 60:
				owner_name += "/" + String(node.name)
				node = node.get_parent()
			printerr("  off: %s found %.2f, the plan says %.2f (%s)" % [p, y, want, owner_name])
	check(misses == 0, "around %s a ray down always finds ground to stand on (%d of %d missed)" % [at, misses, samples])
	check(off <= 1, "around %s the ground is where the plan says (%d of %d are off)" % [at, off, samples])
	var tested := 0
	var no_wall := 0
	var no_floor := 0
	for lot: Dictionary in plan.lots:
		if lot.building == "" or (lot.footprint.centre as Vector2).distance_to(at) > 40.0:
			continue
		var fp: Dictionary = lot.footprint
		var c: Vector2 = fp.centre
		var axis: Vector2 = lot.xaxis
		var h: float = lot.h
		var from := c - axis * (float(fp.hw) + 6.0)
		var wall := _ray(Vector3(from.x, h + 1.2, from.y), Vector3(c.x, h + 1.2, c.y), SOLID_LAYER)
		if wall.is_empty():
			no_wall += 1
		# somewhere inside, a ray down from just above the ground floor lands on that floor (the exact middle may be a stairwell)
		var found := false
		var n := Geo.left_of(axis)
		for off_pt: Vector2 in [Vector2.ZERO, Vector2(0.3, 0.0), Vector2(-0.3, 0.0), Vector2(0.0, 0.3), Vector2(0.0, -0.3), Vector2(0.6, 0.6), Vector2(-0.6, -0.6)]:
			var q := c + axis * float(fp.hw) * off_pt.x + n * float(fp.hd) * off_pt.y
			var floor_hit := _ray(Vector3(q.x, h + 1.2, q.y), Vector3(q.x, h - 3.0, q.y), WALK_LAYER)
			if not floor_hit.is_empty() and absf(floor_hit.position.y - (h + 0.15)) < 0.2:
				found = true
				break
		if not found:
			no_floor += 1
			printerr("  no floor in lot %d (%s) at %s" % [lot.id, lot.building, c])
		tested += 1
	print("world_stream: at %s: %d buildings tested (walls missing %d, floors missing %d)" % [at, tested, no_wall, no_floor])
	check(no_wall == 0, "around %s every building has solid walls (%d of %d have none)" % [at, no_wall, tested])
	check(no_floor == 0, "around %s every building has a walkable ground floor (%d of %d have none)" % [at, no_floor, tested])


# A dry point 14 m back from the water's edge, east of the lake's middle.
func _find_shore() -> Vector2:
	var plan := world.plan
	var dir := Vector2(1.0, 0.25).normalized()
	for k in range(20, 400):
		var q: Vector2 = plan.lake.c + dir * float(k) * 1.0
		if plan.terrain.height(q.x, q.y) > float(plan.lake.level) + 0.6 and not plan.occ.has(q.x, q.y, OccGrid.ROAD | OccGrid.BUILDING):
			return q + dir * 14.0
	return Vector2(536.0, -330.0)


# A body like the player's walks from dry land towards the middle of the lake: it must stop before the water gets deeper than the knees.
func _walk_into_the_lake() -> void:
	var plan := world.plan
	var dir: Vector2 = (plan.lake.c - lake_start).normalized()
	var body := CharacterBody3D.new()
	body.collision_layer = 0
	body.collision_mask = SOLID_LAYER
	var cap := CapsuleShape3D.new()
	cap.radius = 0.28
	cap.height = 1.6
	var cs := CollisionShape3D.new()
	cs.shape = cap
	body.add_child(cs)
	root.add_child(body)
	var pos := lake_start
	var steps := 0
	for i in 400:
		body.global_position = Vector3(pos.x, plan.terrain.height(pos.x, pos.y) + 0.3 + 0.8, pos.y)
		var hit := body.move_and_collide(Vector3(dir.x, 0.0, dir.y) * 0.15)
		if hit != null:
			break
		pos = Vector2(body.global_position.x, body.global_position.z)
		steps += 1
	var depth: float = float(plan.lake.level) - plan.terrain.height(pos.x, pos.y)
	print("world_stream: walked %.1f m towards the lake from %s and stopped where the water is %.2f m deep" % [steps * 0.15, lake_start, depth])
	check(steps * 0.15 > 3.0, "the walk towards the lake got somewhere (%.1f m)" % (steps * 0.15))
	check(steps < 399, "something stops you walking across the lake")
	check(depth < 0.7, "you cannot wade deeper than the knees (stopped in %.2f m of water)" % depth)
	body.queue_free()


func _finish() -> bool:
	var steps := []
	for kind: String in world.step_ms_max:
		steps.append("%s %.1f" % [kind, world.step_ms_max[kind]])
	print("world_stream: slowest main-thread step of each kind (ms, this machine): ", ", ".join(steps))
	print("world_stream: at most %d chunks resident at once; slowest attach step %.1f ms (this machine), %d far and %d near parts built" % [max_chunks,
		world.stats.attach_ms_max, world.stats.far_built, world.stats.near_built])
	if failures == 0:
		print("world_stream: all good")
	quit(1 if failures > 0 else 0)
	return true
