# Walks a body like the player's (the same capsule, the same float height above the floor, the same rule for following the floor) through
# every kind of building in the catalog: in from the street through the front door, and then, in the buildings that have stairs, up to the
# top storey. The world's own tests fire rays at walls and floors; this one makes sure a person actually fits through the doorway, over the
# step and up the stairs.
# Run with  godot --headless -s res://tests/building_walk.gd
extends SceneTree

const SOLID_LAYER := 1
const WALK_LAYER := 2
const BODY_RADIUS := 0.28             # these five are the player's (see scripts/main.gd)
const BODY_HEIGHT := 1.6
const BODY_LIFT := 0.3
const STEP_REACH := 0.45
const STEP_DROP := 0.8
const SPACING := 140.0                # buildings stand this far apart, so nothing of one is near another
const START_OUT := 3.0                # the walk starts this far in front of the facade
const NEED_IN := 1.0                  # and must end at least this far behind it
const CELL := 0.15                    # the search for the way around works on a grid this fine (finer than the slack in a narrow doorway)
const SCAN := 0.3                     # floor spots to check are this far apart
const BLOCK := 0.75                   # and count as in reach if a person can stand within about this far
const MAX_POCKET := 44                # an unreachable stretch of floor of up to this many spots (about 4 m2) is a corner behind furniture, not a sealed room
const STOREY_MIN := 2.8               # a storey is at least this much higher than the one below
const NO_STAIRS := ["church_a", "town_hall_a"]       # more than one level, but the belfry and the clock tower are only there to be looked at from outside

var keys: Array = []
var frames := 0
var failures := 0
var body: CharacterBody3D
var ends: Dictionary = {}             # building index -> [x, z, feet] where the walk through the door ended


func _initialize() -> void:
	BuildingCatalog.load_all()
	var index := 0
	for e: Dictionary in BuildingCatalog.all_entries():
		var key: String = e.key
		var kit := BuildingKit.preload_kit(key)
		keys.append(key)
		var at := Vector3(float(index) * SPACING, 0.0, 0.0)
		index += 1
		if kit.solid != null:
			var solid := StaticBody3D.new()
			solid.collision_layer = SOLID_LAYER
			solid.collision_mask = 0
			var cs := CollisionShape3D.new()
			cs.shape = kit.solid
			solid.add_child(cs)
			solid.position = at
			root.add_child(solid)
		if kit.walk != null:
			var floors := StaticBody3D.new()
			floors.collision_layer = WALK_LAYER
			floors.collision_mask = 0
			var ws := CollisionShape3D.new()
			ws.shape = kit.walk
			floors.add_child(ws)
			floors.position = at
			root.add_child(floors)
	# the ground outside: flat, at the level of the building's pad
	var ground := StaticBody3D.new()
	ground.collision_layer = WALK_LAYER
	ground.collision_mask = 0
	var box := BoxShape3D.new()
	box.size = Vector3(float(keys.size()) * SPACING + 400.0, 1.0, 400.0)
	var gs := CollisionShape3D.new()
	gs.shape = box
	ground.add_child(gs)
	ground.position = Vector3(float(keys.size()) * SPACING * 0.5, -0.5, 0.0)
	root.add_child(ground)
	body = CharacterBody3D.new()
	body.collision_layer = 0
	body.collision_mask = SOLID_LAYER
	var capsule := CapsuleShape3D.new()
	capsule.radius = BODY_RADIUS
	capsule.height = BODY_HEIGHT
	var shape := CollisionShape3D.new()
	shape.shape = capsule
	body.add_child(shape)
	root.add_child(body)


func check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", what)


func _physics_process(_delta: float) -> bool:
	frames += 1
	if frames < 3:
		return false                                    # let the physics server take in the shapes
	for i in keys.size():
		_walk_in(i)
	for i in keys.size():
		_explore(i)
	if failures == 0:
		print("building_walk: all good")
	quit(1 if failures > 0 else 0)
	return true


# The height of the floor under a point as the player finds it: a ray from just above the feet to a little below them. NAN if there is none.
func _floor_under(x: float, z: float, feet: float) -> float:
	var from := Vector3(x, feet + STEP_REACH, z)
	var query := PhysicsRayQueryParameters3D.create(from, from + Vector3(0.0, -(STEP_REACH + STEP_DROP), 0.0), WALK_LAYER)
	var hit := root.get_world_3d().direct_space_state.intersect_ray(query)
	return NAN if hit.is_empty() else float(hit.position.y)


func _body_at(x: float, z: float, feet: float) -> Transform3D:
	return Transform3D(Basis(), Vector3(x, feet + BODY_LIFT + BODY_HEIGHT * 0.5, z))


# One building: from the street, straight in through its door, the way a player pushing the stick forward would.
func _walk_in(index: int) -> void:
	var key: String = keys[index]
	var entry := BuildingCatalog.get_entry(key)
	var door := float(entry.get("door_x", 0.0))
	var x := float(index) * SPACING + door
	var z := START_OUT
	var feet := 0.0
	var stopped := false
	var entered: Array = []                              # where the walk was when it first got NEED_IN behind the facade
	for step in 160:
		var f := _floor_under(x, z, feet)
		if not is_nan(f):
			feet = f
		body.global_transform = _body_at(x, z, feet)
		var motion := Vector3(0.0, 0.0, -0.1)
		var start := body.global_position
		for i in 3:                                     # slide along what is in the way, as the player does
			var hit := body.move_and_collide(motion)
			if hit == null:
				break
			motion = hit.get_remainder().slide(hit.get_normal())
			motion.y = 0.0
			if motion.length() < 0.0005:
				break
		x = body.global_position.x
		z = body.global_position.z
		if (body.global_position - start).length() < 0.002:
			stopped = true
			break
		if entered.is_empty() and z <= -NEED_IN:
			entered = [x, z, feet]
		if z < -NEED_IN - 1.5:
			break
	ends[index] = entered if not entered.is_empty() else [x, z, feet]
	print("building_walk: %-16s door at x=%5.2f  got %5.2f m behind the facade%s" % [key, door, -z, " (stopped)" if stopped else ""])
	check(-z >= NEED_IN, "%s: a person cannot walk in through the front door (stopped %.2f m from the facade, wanted %.1f m in)" % [key, -z, NEED_IN])


# From where the walk through the door ended, everywhere the player can reach on foot: how high does it get, and is there any floor in the
# building that nobody could get to (a room walled off, a doorway with a counter in front of it)?
func _explore(index: int) -> void:
	var key: String = keys[index]
	var entry := BuildingCatalog.get_entry(key)
	var storeys: int = int(entry.get("storeys", 1))
	if not ends.has(index) or -float(ends[index][1]) < NEED_IN:
		return
	var origin_x := float(index) * SPACING
	var lo := Vector2(origin_x + float(entry.get("min_x", 0.0)) - 1.0, float(entry.get("min_z", -20.0)) - 1.0)
	var hi := Vector2(origin_x + float(entry.get("max_x", 20.0)) + 1.0, START_OUT)
	var first: Array = ends[index]
	var seen := {}                                                   # (spot, height) pairs: under a stair and on it are different places
	var queue: Array = [Vector3(first[0], first[2], first[1])]       # x, feet, z
	seen[_cell_key(first[0], first[1], first[2])] = true
	var best := float(first[2])
	var head := 0
	var dirs := [Vector2(CELL, 0.0), Vector2(-CELL, 0.0), Vector2(0.0, CELL), Vector2(0.0, -CELL)]
	while head < queue.size():
		var p: Vector3 = queue[head]
		head += 1
		best = maxf(best, p.y)
		for d: Vector2 in dirs:
			var nx := p.x + d.x
			var nz := p.z + d.y
			if nx < lo.x or nx > hi.x or nz < lo.y or nz > hi.y:
				continue
			var f := _can_step(p, d)
			if is_nan(f):
				continue
			var k := _cell_key(nx, nz, f)
			if seen.has(k):
				continue
			seen[k] = true
			queue.append(Vector3(nx, f, nz))
	if storeys >= 2 and not NO_STAIRS.has(key):
		var want := float(storeys - 1) * STOREY_MIN
		print("building_walk: %-16s %d storeys: on foot you reach %.2f m above the ground floor (%d spots searched)" % [key, storeys, best, queue.size()])
		check(best >= want, "%s: the stairs do not lead up to the top storey (reached %.2f m, wanted %.1f m)" % [key, best, want])
	# every floor spot of the building inside the footprint, and whether there is somewhere a person can stand close to it
	var reached := {}
	for q: Vector3 in queue:
		reached[Vector3i(int(floor(q.x / BLOCK)), int(floor(q.z / BLOCK)), int(round(q.y / 0.5)))] = true
	var floor_cells := 0
	var out_of_reach := {}                                              # floor spots with nowhere to stand nearby: Vector2i -> true
	var inside_lo := Vector2(origin_x + float(entry.get("min_x", 0.0)) + 0.3, float(entry.get("min_z", -20.0)) + 0.6)
	var inside_hi := Vector2(origin_x + float(entry.get("max_x", 20.0)) - 0.3, -0.3)
	var gx0 := int(ceil(inside_lo.x / SCAN))
	var gx1 := int(floor(inside_hi.x / SCAN))
	var gz0 := int(ceil(inside_lo.y / SCAN))
	var gz1 := int(floor(inside_hi.y / SCAN))
	for level in storeys:
		var h := 0.15 + float(level) * 2.9
		for gx in range(gx0, gx1 + 1):
			for gz in range(gz0, gz1 + 1):
				var fx := float(gx) * SCAN
				var fz := float(gz) * SCAN
				var f := _floor_under(fx, fz, h)
				if is_nan(f) or absf(f - h) > 0.1:
					continue                                    # no floor at this level here (a stairwell, or outside the walls)
				if _walkable_above(fx, fz, h) or _inside_solid(fx, fz, h):
					continue                                    # under a flight of stairs, or inside a shelf or a table: no room to stand
				floor_cells += 1
				if not _near_reached(reached, fx, fz, int(round(h / 0.5))):
					out_of_reach[Vector3i(gx, gz, level)] = true
	# stretches of unreachable floor: the biggest is what matters
	var biggest := 0
	var biggest_at := ""
	var done := {}
	for spot: Vector3i in out_of_reach:
		if done.has(spot):
			continue
		var stack: Array = [spot]
		done[spot] = true
		var size := 0
		while not stack.is_empty():
			var cur: Vector3i = stack.pop_back()
			size += 1
			for d: Vector3i in [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 1, 0), Vector3i(0, -1, 0)]:
				var nb := cur + d
				if out_of_reach.has(nb) and not done.has(nb):
					done[nb] = true
					stack.append(nb)
		if size > biggest:
			biggest = size
			biggest_at = "x %.1f, y %.1f, %.2f m up" % [float(spot.x) * SCAN - origin_x, -float(spot.y) * SCAN, 0.15 + float(spot.z) * 2.9]
	print("building_walk: %-16s %d floor spots, %d out of reach, the biggest stretch %d%s" % [key, floor_cells, out_of_reach.size(), biggest,
		"" if biggest == 0 else " (near " + biggest_at + ")"])
	check(biggest <= MAX_POCKET, "%s: a part of the floor cannot be reached on foot (%d spots in one stretch, near %s)" % [key, biggest, biggest_at])


# Is this spot under a block of furniture, a shelf or a table? (A ray down onto it from above meets the solid's top; nothing else in these
# buildings is solid overhead, the ceilings are not.)
func _inside_solid(x: float, z: float, h: float) -> bool:
	var query := PhysicsRayQueryParameters3D.create(Vector3(x, h + 3.5, z), Vector3(x, h + 0.05, z), SOLID_LAYER)
	return not root.get_world_3d().direct_space_state.intersect_ray(query).is_empty()


# Is there a floor (a stair's ramp) between 0.1 and 2.0 m above this spot? Then nobody can stand here.
func _walkable_above(x: float, z: float, h: float) -> bool:
	var query := PhysicsRayQueryParameters3D.create(Vector3(x, h + 0.1, z), Vector3(x, h + 2.0, z), WALK_LAYER)
	return not root.get_world_3d().direct_space_state.intersect_ray(query).is_empty()


# Is there somewhere the person reached close to this floor spot (the block it is in or the ones around it), at about the same height?
func _near_reached(reached: Dictionary, x: float, z: float, level_key: int) -> bool:
	var bx := int(floor(x / BLOCK))
	var bz := int(floor(z / BLOCK))
	for dx in [-1, 0, 1]:
		for dz in [-1, 0, 1]:
			for dl in [-1, 0, 1]:
				if reached.has(Vector3i(bx + dx, bz + dz, level_key + dl)):
					return true
	return false


# Can the player walk from `p` (x, feet, z) one cell in direction `d`? In small steps, like frames: the body must not be blocked, and under
# every step there must be a floor to follow (which is how a ramp lifts the feet out of the way of an edge). Returns the new feet height, or NAN.
func _can_step(p: Vector3, d: Vector2) -> float:
	var x := p.x
	var z := p.z
	var feet := p.y
	var n := 3
	var sub := Vector3(d.x / float(n), 0.0, d.y / float(n))
	for i in n:
		if body.test_move(_body_at(x, z, feet), sub):
			return NAN
		x += sub.x
		z += sub.z
		var f := _floor_under(x, z, feet)
		if is_nan(f):
			return NAN
		feet = f
	return feet


func _cell_key(x: float, z: float, feet: float) -> int:
	return (int(round(x / CELL)) * 100000 + int(round(z / CELL))) * 256 + int(round(feet / 0.2))
