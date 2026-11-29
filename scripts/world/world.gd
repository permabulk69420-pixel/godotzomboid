# The streamed open world. It owns the plan (generated from a seed on a worker thread), builds chunks around the player on worker
# threads, and attaches their results to the scene a little at a time on the main thread, so that walking never causes a long frame.
#
#   planning   the plan is being generated on a worker thread (the headset keeps showing frames meanwhile)
#   preparing  building kits and trees are unpacked on the main thread, a few per frame
#   loading    chunks around the player are built and attached; ready_to_play fires when the ones right around them are in
#   ready      streaming: chunks come in ahead of the player and are freed behind
#
# Every chunk in range has a FAR part (three cheap draw calls: plain-coloured ground, low-poly buildings, stand-in trees). The chunks
# closer than NEAR_LOAD_RADIUS also get a NEAR part (textured ground, real buildings and rooms, trees, grass, props, and all the
# collision). A chunk shows its near part only while it is within TIER0_RADIUS of the player and its far part otherwise, so what the
# headset draws depends on how much is close by, not on how big the world is. A chunk is only shown once complete: nothing pops in half-built.
class_name World
extends Node3D

signal ready_to_play
signal chunk_ready(c: Vector2i)        # a chunk's near part is in: there is collision, rooms and props there, ready for a game to fill with its own things
signal chunk_freed(c: Vector2i)        # a chunk that was ready has lost its near part (or has gone altogether): take back what you put there

const SOLID_LAYER := 1                 # things you bump into
const WALK_LAYER := 2                  # things you stand on
const INTERIOR_VISIBLE := 32.0         # rooms are only drawn within this distance

const LOAD_RADIUS := 300.0             # chunks closer than this (to their nearest edge) get a far part
const UNLOAD_RADIUS := 360.0           # and everything is freed beyond this
const NEAR_LOAD_RADIUS := 132.0        # chunks closer than this get a near part (before the player can reach TIER0_RADIUS)
const NEAR_UNLOAD_RADIUS := 168.0      # and lose it again beyond this
const TIER0_RADIUS := 108.0            # a chunk whose centre is closer than this is drawn in full detail
const TIER_HYSTERESIS := 14.0
const READY_RADIUS := 70.0             # play can start when everything this close is in
const ATTACH_BUDGET_MS := 2.5          # main-thread time per frame spent attaching chunks
const MAX_BUILDS := 3                  # chunk parts built at the same time on worker threads
const STEP_PERIOD := 0.2

var world_seed := 1
var plan: WorldPlan
var builder: ChunkBuilder
var focus: Node3D
var state := "planning"
var chunks: Dictionary = {}            # Vector2i -> chunk record
var stats := {"far_built": 0, "near_built": 0, "freed": 0, "build_ms_total": 0.0, "build_ms_max": 0.0, "attach_ms_max": 0.0, "plan_ms": 0.0, "kits_ms": 0.0}
var step_ms_max: Dictionary = {}       # slowest main-thread attach step of each kind, in ms (for tools)

var _plan_done := false
var _plan_task := -1
var _pending: Dictionary = {}          # "x,z,part" -> task id
var _results: Array = []
var _results_mutex := Mutex.new()
var _kit_queue: Array = []
var _material_queue: Array = []
var _warm_node: Node3D
var _warm_frames := 0
var _materials_started := false
var _timer := 0.0
var _jobs_wanted: Array = []           # [priority, chunk, part]
var _attach_order: Array = []          # chunk records that still have steps to run, nearest first
var _focus_pos := Vector2.ZERO
var _start_msec := 0
var _loading_text := ""


func _init(seed_value: int = 1) -> void:
	world_seed = seed_value


func _ready() -> void:
	name = "World"
	_start_msec = Time.get_ticks_msec()
	Materials.average_linear("lawn")              # reads the material list now, on the main thread, before workers need it
	TreeKit.load_all()
	VegKit.make()
	PropKit.load_all()
	_plan_task = WorkerThreadPool.add_task(_plan_job)


func _plan_job() -> void:
	var t0 := Time.get_ticks_msec()
	plan = WorldPlan.new().generate(world_seed)
	stats.plan_ms = Time.get_ticks_msec() - t0
	_plan_done = true


# The workers use this node's plan, builder and mutex, so they must be finished before it goes (quitting while chunks are being built).
func _exit_tree() -> void:
	if _plan_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_plan_task)
		_plan_task = -1
	for key: String in _pending:
		WorkerThreadPool.wait_for_task_completion(_pending[key])
	_pending.clear()


func loading_text() -> String:
	return _loading_text


func is_ready() -> bool:
	return state == "ready"


func _process(delta: float) -> void:
	match state:
		"planning":
			_loading_text = "Generating the world..."
			if _plan_done:
				WorkerThreadPool.wait_for_task_completion(_plan_task)
				_plan_task = -1
				_begin_prepare()
		"preparing":
			_prepare_step()
		"warming":
			_warm_step()
		"loading", "ready":
			_stream(delta)


# ---- preparing ---------------------------------------------------------------------------------------------------------------------------

# Four invisible walls round the edge of the map (the land and the roads end there; the walls keep you from walking off).
func _add_edge_walls() -> void:
	var half := WorldPlan.HALF
	var thick := 6.0
	var length := half * 2.0 + 20.0
	var body := StaticBody3D.new()
	body.name = "EdgeWalls"
	body.collision_layer = SOLID_LAYER
	body.collision_mask = 0
	for side in 4:
		var cs := CollisionShape3D.new()
		var shape := BoxShape3D.new()
		var along_x := side < 2
		shape.size = Vector3(length, 80.0, thick) if along_x else Vector3(thick, 80.0, length)
		cs.shape = shape
		var d := half + thick * 0.5 - 2.5
		cs.position = Vector3(0.0, 30.0, -d if side == 0 else d) if along_x else Vector3(-d if side == 2 else d, 30.0, 0.0)
		body.add_child(cs)
	add_child(body)


func _begin_prepare() -> void:
	_add_edge_walls()
	var keys := {}
	for lot: Dictionary in plan.lots:
		if lot.building != "":
			keys[lot.building] = true
	_kit_queue = keys.keys()
	state = "preparing"
	_start_msec = Time.get_ticks_msec()


func _prepare_step() -> void:
	var t0 := Time.get_ticks_msec()
	while not _kit_queue.is_empty() and Time.get_ticks_msec() - t0 < 6:
		BuildingKit.preload_kit(_kit_queue.pop_back())
	if _kit_queue.is_empty() and _material_queue.is_empty() and not _materials_started:
		_materials_started = true
		ChunkBuilder.register_palette()
		TintPalette.freeze()
		TintPalette.texture()
		_material_queue = Materials.preload_steps()
	while _kit_queue.is_empty() and not _material_queue.is_empty() and Time.get_ticks_msec() - t0 < 6:
		(_material_queue.pop_front() as Callable).call()
	_loading_text = "Preparing buildings and materials (%d left)..." % (_kit_queue.size() + _material_queue.size())
	if _kit_queue.is_empty() and _material_queue.is_empty() and _materials_started:
		stats.kits_ms = Time.get_ticks_msec() - _start_msec
		builder = ChunkBuilder.new(plan)
		_begin_warm()


# Shaders compile the first time something using them is drawn, which on a headset is a visible hitch. So every material is drawn once,
# tiny, right in front of the viewer while the world is still loading.
func _begin_warm() -> void:
	state = "warming"
	_warm_frames = 0
	_warm_node = Node3D.new()
	_warm_node.name = "Warmup"
	if focus != null:
		focus.add_child(_warm_node)
	else:
		add_child(_warm_node)
	_warm_node.position = Vector3(0.0, 0.0, -0.8)
	var quad := MeshBatch.new()
	quad.add_quad([Vector3(-0.5, -0.5, 0), Vector3(0.5, -0.5, 0), Vector3(0.5, 0.5, 0), Vector3(-0.5, 0.5, 0)], Vector3.BACK,
		[Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
	var mesh := ChunkBuilder._make_mesh(quad)
	var keys := ["lawn", "asphalt", "concrete", "paving", "gravel", "dirt", "painted", "glass", "far_ground", "far_arch", "ivy", "foliage_tree",
		"tex:siding", "tex:brick", "tex:stucco", "tex:shingles"]
	for key in keys:
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = Materials.for_batch(key)
		mi.scale = Vector3.ONE * 0.02
		_warm_node.add_child(mi)
	# instanced versions (MultiMesh uses its own shader variants)
	for pair in [[TreeKit.far_mesh, Materials.for_batch("far_tree")], [TreeKit.far_cone, Materials.for_batch("far_tree")], [VegKit.grass_mesh, Materials.foliage_shaded("grass", false)]]:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = pair[0]
		mm.instance_count = 1
		mm.set_instance_transform(0, Transform3D(Basis.from_scale(Vector3.ONE * 0.02), Vector3.ZERO))
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.material_override = pair[1]
		_warm_node.add_child(mmi)
	if not TreeKit.meshes.is_empty():
		var mm2 := MultiMesh.new()
		mm2.transform_format = MultiMesh.TRANSFORM_3D
		mm2.mesh = TreeKit.meshes.values()[0]
		mm2.instance_count = 1
		mm2.set_instance_transform(0, Transform3D(Basis.from_scale(Vector3.ONE * 0.01), Vector3.ZERO))
		var mmi2 := MultiMeshInstance3D.new()
		mmi2.multimesh = mm2
		mmi2.material_override = Materials.foliage_shaded("leaf_cluster", true)
		_warm_node.add_child(mmi2)
	# the indoor materials, on a real interior mesh
	for key: String in BuildingKit._cache:
		var kit: Dictionary = BuildingKit._cache[key]
		if kit.interior != null:
			var interior := MeshInstance3D.new()
			interior.mesh = kit.interior
			var fake := {"inside": Styles.INSIDE[0], "fabric": Styles.FABRIC[0], "door": Styles.DOOR[0]}
			for i in (kit.interior_names as PackedStringArray).size():
				interior.set_surface_override_material(i, Materials.for_house_surface(kit.interior_names[i], fake))
			interior.scale = Vector3.ONE * 0.003
			_warm_node.add_child(interior)
			break
	_loading_text = "Warming up the renderer..."


func _warm_step() -> void:
	_warm_frames += 1
	if _warm_frames >= 4:
		_warm_node.queue_free()
		_warm_node = null
		state = "loading"


# ---- streaming ------------------------------------------------------------------------------------------------------------------------

func _stream(delta: float) -> void:
	if focus != null:
		_focus_pos = Vector2(focus.global_position.x, focus.global_position.z)
	_timer -= delta
	if _timer <= 0.0:
		_timer = STEP_PERIOD
		_update_wanted()
		_update_tiers()
		_unload_step()
	_start_jobs()
	_collect_results()
	_run_attach_steps()
	if state == "loading":
		if _near_ready_around(_focus_pos, READY_RADIUS):
			state = "ready"
			ready_to_play.emit()
		else:
			_loading_text = "Building the neighbourhood (%d jobs)..." % (_pending.size() + _jobs_wanted.size())


static func _rect_distance(c: Vector2i, p: Vector2) -> float:
	var lo := Vector2(c.x * WorldPlan.CHUNK, c.y * WorldPlan.CHUNK)
	var d := Vector2(maxf(maxf(lo.x - p.x, 0.0), p.x - (lo.x + WorldPlan.CHUNK)), maxf(maxf(lo.y - p.y, 0.0), p.y - (lo.y + WorldPlan.CHUNK)))
	return d.length()


static func _in_world(c: Vector2i) -> bool:
	var h := WorldPlan.CHUNKS / 2
	return c.x >= -h and c.x < h and c.y >= -h and c.y < h


static func _job_key(c: Vector2i, part: int) -> String:
	return "%d,%d,%d" % [c.x, c.y, part]


# Decide which chunk parts should be built next: near parts first (they matter most), nearest first.
func _update_wanted() -> void:
	_jobs_wanted.clear()
	var c0 := WorldPlan.chunk_of(_focus_pos)
	var reach := int(ceil(LOAD_RADIUS / WorldPlan.CHUNK)) + 1
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			var c := Vector2i(c0.x + dx, c0.y + dz)
			if not _in_world(c):
				continue
			var d := _rect_distance(c, _focus_pos)
			if d > LOAD_RADIUS:
				continue
			var rec: Dictionary = chunks.get(c, {})
			if rec.is_empty():
				if not _pending.has(_job_key(c, ChunkBuilder.PART_FAR)):
					_jobs_wanted.append([d + 0.5, c, ChunkBuilder.PART_FAR])
			elif rec.far_ready and rec.near_state == 0 and d <= NEAR_LOAD_RADIUS and not _pending.has(_job_key(c, ChunkBuilder.PART_NEAR)):
				_jobs_wanted.append([d, c, ChunkBuilder.PART_NEAR])
	_jobs_wanted.sort_custom(func(a, b): return a[0] < b[0])


func _start_jobs() -> void:
	while _pending.size() < MAX_BUILDS and not _jobs_wanted.is_empty():
		var job: Array = _jobs_wanted.pop_front()
		var c: Vector2i = job[1]
		var part: int = job[2]
		var key := _job_key(c, part)
		if _pending.has(key):
			continue
		if part == ChunkBuilder.PART_FAR and chunks.has(c):
			continue
		if part == ChunkBuilder.PART_NEAR and (not chunks.has(c) or chunks[c].near_state != 0):
			continue
		if part == ChunkBuilder.PART_NEAR:
			chunks[c].near_state = 1
		_pending[key] = WorkerThreadPool.add_task(_build_job.bind(c, part))


func _build_job(c: Vector2i, part: int) -> void:
	var data := builder.build(c, part)
	_results_mutex.lock()
	_results.append(data)
	_results_mutex.unlock()


func _collect_results() -> void:
	_results_mutex.lock()
	var got := _results.duplicate()
	_results.clear()
	_results_mutex.unlock()
	for data: Dictionary in got:
		var c: Vector2i = data.c
		var part: int = data.part
		var key := _job_key(c, part)
		if _pending.has(key):
			WorkerThreadPool.wait_for_task_completion(_pending[key])
			_pending.erase(key)
		stats.far_built += 1 if part == ChunkBuilder.PART_FAR else 0
		stats.near_built += 1 if part == ChunkBuilder.PART_NEAR else 0
		stats.build_ms_total += data.stats.build_ms
		stats.build_ms_max = maxf(stats.build_ms_max, data.stats.build_ms)
		var d := _rect_distance(c, _focus_pos)
		if part == ChunkBuilder.PART_FAR:
			if d <= UNLOAD_RADIUS:
				_begin_far(c, data)
		elif chunks.has(c) and d <= NEAR_UNLOAD_RADIUS:
			_begin_near(chunks[c], data)
		elif chunks.has(c):
			chunks[c].near_state = 0


# Do all the chunks within `radius` of the point have their near part in place (so there is ground to stand on)?
func _near_ready_around(p: Vector2, radius: float) -> bool:
	var c0 := WorldPlan.chunk_of(p)
	var reach := int(ceil(radius / WorldPlan.CHUNK)) + 1
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			var c := Vector2i(c0.x + dx, c0.y + dz)
			if not _in_world(c) or _rect_distance(c, p) > radius:
				continue
			if not chunks.has(c) or chunks[c].near_state != 2:
				return false
	return true


# Has the ground round a point been built all the way? Everything within `near_radius` has its near part attached (textures, collision, rooms), and
# everything within `far_radius` at least its far part. Unlike is_area_loaded this does not wait for the whole streaming queue to drain, so it is
# what a game should wait for after putting the player somewhere far away (the warp does).
func is_ground_ready(p: Vector2, near_radius: float = READY_RADIUS, far_radius: float = 0.0) -> bool:
	if state != "ready" and state != "loading":
		return false
	if not _near_ready_around(p, near_radius):
		return false
	if far_radius > 0.0:
		var c0 := WorldPlan.chunk_of(p)
		var reach := int(ceil(far_radius / WorldPlan.CHUNK)) + 1
		for dz in range(-reach, reach + 1):
			for dx in range(-reach, reach + 1):
				var c := Vector2i(c0.x + dx, c0.y + dz)
				if _in_world(c) and _rect_distance(c, p) <= far_radius and (not chunks.has(c) or not chunks[c].far_ready):
					return false
	return true


# For tools that teleport around: everything in `radius` of the point is built (far parts), and what is in NEAR_LOAD_RADIUS has its near part.
func is_area_loaded(p: Vector2, radius: float) -> bool:
	if state != "ready" and state != "loading":
		return false
	if not _attach_order.is_empty() or not _pending.is_empty():
		return false
	for c: Vector2i in chunks:                      # chunks left behind by a teleport must have been freed too
		var d0 := _rect_distance(c, p)
		if d0 > UNLOAD_RADIUS or (chunks[c].near_state == 2 and d0 > NEAR_UNLOAD_RADIUS):
			return false
	var c0 := WorldPlan.chunk_of(p)
	var reach := int(ceil(maxf(radius, NEAR_LOAD_RADIUS) / WorldPlan.CHUNK)) + 1
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			var c := Vector2i(c0.x + dx, c0.y + dz)
			if not _in_world(c):
				continue
			var d := _rect_distance(c, p)
			if d > radius and d > NEAR_LOAD_RADIUS:
				continue
			if not chunks.has(c) or not chunks[c].far_ready:
				return false
			if d <= NEAR_LOAD_RADIUS and chunks[c].near_state != 2:
				return false
	return true


# ---- attaching (main thread, in small steps) --------------------------------------------------------------------------------------------

func _begin_far(c: Vector2i, data: Dictionary) -> void:
	var node := Node3D.new()
	node.name = "C_%d_%d" % [c.x, c.y]
	add_child(node)
	var far := Node3D.new()
	far.name = "Far"
	far.visible = false
	node.add_child(far)
	var rec := {"c": c, "node": node, "far_node": far, "near_node": null, "far_ready": false, "near_state": 0, "tier": -1, "steps": [], "groups": {}, "data": data}
	chunks[c] = rec
	var steps: Array = rec.steps
	steps.append(_tag("far", _step_far.bind(rec)))
	_queue(rec)


func _begin_near(rec: Dictionary, data: Dictionary) -> void:
	var near := Node3D.new()
	near.name = "Near"
	near.visible = false
	(rec.node as Node3D).add_child(near)
	rec.near_node = near
	rec.near_data = data
	rec.groups = {}
	var steps: Array = rec.steps
	for m: Dictionary in data.meshes:
		steps.append(_tag("mesh", _step_mesh.bind(rec, m)))
	for m: Dictionary in data.mms:
		if m.has("mm"):
			steps.append(_tag("mm", _step_mm.bind(rec, m)))
	for i in data.interiors.size():
		steps.append(_tag("interior", _step_interior.bind(rec, i)))
	steps.append(_tag("occluders", _step_occluders.bind(rec)))
	steps.append(_tag("ground_collision", _step_ground_collision.bind(rec)))
	var solid: Array = data.solid
	for i in range(0, solid.size(), 12):
		steps.append(_tag("solid", _step_solid.bind(rec, i)))
	steps.append(_tag("walk", _step_walk.bind(rec)))
	steps.append(_tag("finish", _step_finish_near.bind(rec)))
	_queue(rec)


static func _tag(kind: String, call: Callable) -> Dictionary:
	return {"kind": kind, "call": call}


func _queue(rec: Dictionary) -> void:
	if not _attach_order.has(rec):
		_attach_order.append(rec)
	_attach_order.sort_custom(func(a, b): return _rect_distance(a.c, _focus_pos) < _rect_distance(b.c, _focus_pos))


func _run_attach_steps() -> void:
	var t0 := Time.get_ticks_usec()
	var budget := ATTACH_BUDGET_MS * 1000.0
	if state == "loading":
		budget = 20000.0                   # while loading there is no frame to protect yet
	while not _attach_order.is_empty() and Time.get_ticks_usec() - t0 < budget:
		var rec: Dictionary = _attach_order[0]
		if not is_instance_valid(rec.node) or (rec.steps as Array).is_empty():
			_attach_order.pop_front()
			continue
		_run_step((rec.steps as Array).pop_front())
		if (rec.steps as Array).is_empty():
			_attach_order.pop_front()
	stats.attach_ms_max = maxf(stats.attach_ms_max, (Time.get_ticks_usec() - t0) / 1000.0)


func _run_step(step: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	(step.call as Callable).call()
	var ms := (Time.get_ticks_usec() - t0) / 1000.0
	if ms > float(step_ms_max.get(step.kind, 0.0)):
		step_ms_max[step.kind] = ms


func _step_far(rec: Dictionary) -> void:
	var data: Dictionary = rec.data
	var far: Node3D = rec.far_node
	for m: Dictionary in data.meshes:
		var mi := MeshInstance3D.new()
		mi.name = m.key
		mi.mesh = m.mesh
		mi.material_override = Materials.for_batch(m.key)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		far.add_child(mi)
	if data.has("far_mm"):
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "far_trees"
		mmi.multimesh = data.far_mm
		mmi.material_override = Materials.for_batch("far_tree")
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		far.add_child(mmi)
	rec.far_ready = true
	rec.data = null
	_apply_tier(rec, _tier_for(rec.c, -1))


func _group(rec: Dictionary, name: String) -> Node3D:
	if not rec.groups.has(name):
		var g := Node3D.new()
		g.name = name
		(rec.near_node as Node3D).add_child(g)
		rec.groups[name] = g
	return rec.groups[name]


func _step_mesh(rec: Dictionary, m: Dictionary) -> void:
	var key: String = m.key
	var mi := MeshInstance3D.new()
	mi.name = key.replace(":", "_")
	mi.mesh = m.mesh
	mi.material_override = Materials.for_batch(key)
	if m.group == "ground" or key in ChunkBuilder.NO_SHADOW_KEYS or m.group == "props":
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_group(rec, m.group).add_child(mi)


func _step_mm(rec: Dictionary, m: Dictionary) -> void:
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "MM_" + String(m.name)
	mmi.multimesh = m.mm
	mmi.material_override = Materials.foliage_shaded("grass", false) if m.grass else Materials.foliage_shaded("leaf_cluster", true)
	if m.grass:
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_group(rec, "grass" if m.grass else "trees").add_child(mmi)


func _step_interior(rec: Dictionary, index: int) -> void:
	var item: Dictionary = rec.near_data.interiors[index]
	var kit := BuildingKit.get_kit(item.key)
	var mi := MeshInstance3D.new()
	mi.name = "Interior"
	mi.mesh = kit.interior
	for i in (kit.interior_names as PackedStringArray).size():
		mi.set_surface_override_material(i, Materials.for_house_surface(kit.interior_names[i], item.style))
	mi.transform = item.xf
	mi.visibility_range_end = INTERIOR_VISIBLE
	mi.visibility_range_end_margin = 2.0
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_group(rec, "interiors").add_child(mi)


func _step_occluders(rec: Dictionary) -> void:
	var g := _group(rec, "occluders")
	for o: Dictionary in rec.near_data.occluders:
		var oi := OccluderInstance3D.new()
		oi.occluder = o.occluder
		oi.transform = o.xf
		g.add_child(oi)
	for q: Dictionary in rec.near_data.quad_occluders:
		var shape := QuadOccluder3D.new()
		shape.size = q.size
		var oi := OccluderInstance3D.new()
		oi.occluder = shape
		oi.transform = q.xf
		g.add_child(oi)


func _step_ground_collision(rec: Dictionary) -> void:
	var c: Vector2i = rec.c
	var body := StaticBody3D.new()
	body.name = "GroundBody"
	body.collision_layer = WALK_LAYER
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	cs.shape = rec.near_data.height_shape
	cs.transform = Transform3D(Basis.from_scale(Vector3(WorldPlan.CHUNK / ChunkBuilder.CELLS, 1.0, WorldPlan.CHUNK / ChunkBuilder.CELLS)),
		Vector3((c.x + 0.5) * WorldPlan.CHUNK, 0.0, (c.y + 0.5) * WorldPlan.CHUNK))
	body.add_child(cs)
	if rec.near_data.has("road_shape"):
		var cr := CollisionShape3D.new()
		cr.shape = rec.near_data.road_shape
		body.add_child(cr)
	_group(rec, "colliders").add_child(body)
	if rec.near_data.has("lake_shape"):
		# deep water: a cliff only the player's body (solid layer) feels, so you can wade to your knees and no further
		var wall := StaticBody3D.new()
		wall.name = "LakeWall"
		wall.collision_layer = SOLID_LAYER
		wall.collision_mask = 0
		var wcs := CollisionShape3D.new()
		wcs.shape = rec.near_data.lake_shape
		wcs.transform = cs.transform
		wall.add_child(wcs)
		_group(rec, "colliders").add_child(wall)


func _step_solid(rec: Dictionary, start: int) -> void:
	var list: Array = rec.near_data.solid
	var colliders := _group(rec, "colliders")
	var body := colliders.get_node_or_null("SolidBody") as StaticBody3D
	if body == null:
		body = StaticBody3D.new()
		body.name = "SolidBody"
		body.collision_layer = SOLID_LAYER
		body.collision_mask = 0
		colliders.add_child(body)
	for i in range(start, mini(start + 12, list.size())):
		var cs := CollisionShape3D.new()
		cs.shape = list[i].shape
		cs.transform = list[i].xf
		body.add_child(cs)


func _step_walk(rec: Dictionary) -> void:
	var walk: Array = rec.near_data.walk
	if walk.is_empty():
		return
	var body := StaticBody3D.new()
	body.name = "FloorBody"
	body.collision_layer = WALK_LAYER
	body.collision_mask = 0
	body.add_to_group("house_floor")            # the player uses this to tell when they are indoors
	for w: Dictionary in walk:
		var cs := CollisionShape3D.new()
		cs.shape = w.shape
		cs.transform = w.xf
		body.add_child(cs)
	_group(rec, "colliders").add_child(body)


func _step_finish_near(rec: Dictionary) -> void:
	rec.near_state = 2
	rec.near_data = null
	_apply_tier(rec, _tier_for(rec.c, rec.tier))
	chunk_ready.emit(rec.c)


# ---- which part of each chunk is shown -------------------------------------------------------------------------------------------------------

func _tier_for(c: Vector2i, current: int) -> int:
	var centre := Vector2((c.x + 0.5) * WorldPlan.CHUNK, (c.y + 0.5) * WorldPlan.CHUNK)
	var d := centre.distance_to(_focus_pos)
	if current == 0:
		return 0 if d < TIER0_RADIUS + TIER_HYSTERESIS else 1
	return 0 if d < TIER0_RADIUS else 1


func _update_tiers() -> void:
	for c: Vector2i in chunks:
		var rec: Dictionary = chunks[c]
		if not rec.far_ready:
			continue
		var t := _tier_for(c, rec.tier)
		if t != rec.tier:
			_apply_tier(rec, t)


func _apply_tier(rec: Dictionary, tier: int) -> void:
	rec.tier = tier
	var show_near: bool = rec.near_state == 2 and tier == 0
	(rec.far_node as Node3D).visible = not show_near
	if rec.near_node != null:
		(rec.near_node as Node3D).visible = show_near


# ---- freeing --------------------------------------------------------------------------------------------------------------------------------

func _unload_step() -> void:
	for c: Vector2i in chunks.keys():
		var rec: Dictionary = chunks[c]
		var d := _rect_distance(c, _focus_pos)
		if d > UNLOAD_RADIUS:
			_attach_order.erase(rec)
			(rec.node as Node3D).queue_free()
			chunks.erase(c)
			stats.freed += 1
			if rec.near_state == 2:
				chunk_freed.emit(c)
			return                                  # one per step, so freeing is spread over frames
		if rec.near_state == 2 and d > NEAR_UNLOAD_RADIUS:
			(rec.near_node as Node3D).queue_free()
			rec.near_node = null
			rec.near_state = 0
			rec.groups = {}
			stats.freed += 1
			chunk_freed.emit(c)
			return


# ---- tools and tests -----------------------------------------------------------------------------------------------------------------------

# Build and attach a chunk's far and near parts right now on the calling thread (for tests and tools; never called while playing).
func load_chunk_now(c: Vector2i, near: bool = true) -> void:
	if not chunks.has(c):
		_begin_far(c, builder.build(c, ChunkBuilder.PART_FAR))
		var rec0: Dictionary = chunks[c]
		_attach_order.erase(rec0)
		while not (rec0.steps as Array).is_empty():
			_run_step((rec0.steps as Array).pop_front())
	var rec: Dictionary = chunks[c]
	if near and rec.near_state == 0:
		rec.near_state = 1
		_begin_near(rec, builder.build(c, ChunkBuilder.PART_NEAR))
		_attach_order.erase(rec)
		while not (rec.steps as Array).is_empty():
			_run_step((rec.steps as Array).pop_front())


func status_text() -> String:
	if state != "ready":
		return _loading_text
	var near := 0
	for c: Vector2i in chunks:
		if chunks[c].near_state == 2:
			near += 1
	return "World: %d chunks (%d near)  jobs %d  attach %d  build avg %.0f max %.0f ms  attach max %.1f ms" % [chunks.size(), near, _pending.size(),
		_attach_order.size(), stats.build_ms_total / maxf(stats.far_built + stats.near_built, 1.0), stats.build_ms_max, stats.attach_ms_max]
