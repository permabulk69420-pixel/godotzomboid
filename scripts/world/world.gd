# The streamed open world. It owns the plan (generated from a seed on a worker thread), builds chunks around the player on worker
# threads, and attaches their results to the scene a little at a time on the main thread, so that walking never causes a long frame.
#
#   planning   the plan is being generated on a worker thread (the headset keeps showing frames meanwhile)
#   preparing  building kits and trees are unpacked on the main thread, a few per frame
#   loading    chunks around the player are built and attached; ready_to_play fires when the ones right around them are in
#   ready      streaming: chunks come in ahead of the player and are freed behind
#
# A chunk is only shown once it is complete, so nothing ever pops in half-built. How much of a chunk is visible depends on how far it
# is from the player (its "tier"): near chunks have everything (small props, grass, rooms, shadows), far ones only the land, the
# buildings' outsides and the trees. That, not the size of the world, is what the headset has to draw.
class_name World
extends Node3D

signal ready_to_play

const SOLID_LAYER := 1                 # things you bump into
const WALK_LAYER := 2                  # things you stand on
const INTERIOR_VISIBLE := 32.0         # rooms are only drawn within this distance

const LOAD_RADIUS := 180.0             # chunks closer than this (to their nearest edge) are built
const UNLOAD_RADIUS := 252.0           # and freed beyond this
const READY_RADIUS := 70.0             # play can start when everything this close is in
const TIER0_RADIUS := 112.0            # full detail: small props, grass, rooms, shadows
const TIER1_RADIUS := 176.0            # mid: lamps, outsides, trees; beyond it is also fine, it just has the least
const TIER_HYSTERESIS := 14.0
const ATTACH_BUDGET_MS := 2.5          # main-thread time per frame spent attaching chunks
const MAX_BUILDS := 2                  # chunks built at the same time on worker threads
const STEP_PERIOD := 0.2

var world_seed := 1
var plan: WorldPlan
var builder: ChunkBuilder
var focus: Node3D
var state := "planning"
var chunks: Dictionary = {}            # Vector2i -> chunk record
var stats := {"built": 0, "freed": 0, "build_ms_total": 0.0, "build_ms_max": 0.0, "attach_ms_max": 0.0, "plan_ms": 0.0, "kits_ms": 0.0}

var _plan_done := false
var _plan_task := -1
var _pending: Dictionary = {}          # Vector2i -> task id
var _results: Array = []
var _results_mutex := Mutex.new()
var _kit_queue: Array = []
var _timer := 0.0
var _wanted: Array = []
var _attach_order: Array = []          # chunk records that still have steps to run, nearest first
var _focus_pos := Vector2.ZERO
var _start_msec := 0
var _loading_text := ""


func _init(seed_value: int = 1) -> void:
	world_seed = seed_value


func _ready() -> void:
	name = "World"
	_start_msec = Time.get_ticks_msec()
	TreeKit.load_all()
	VegKit.make()
	_plan_task = WorkerThreadPool.add_task(_plan_job)


func _plan_job() -> void:
	var t0 := Time.get_ticks_msec()
	plan = WorldPlan.new().generate(world_seed)
	stats.plan_ms = Time.get_ticks_msec() - t0
	_plan_done = true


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
				_begin_prepare()
		"preparing":
			_prepare_step()
		"loading", "ready":
			_stream(delta)


# ---- preparing ---------------------------------------------------------------------------------------------------------------------------

func _begin_prepare() -> void:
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
	_loading_text = "Preparing buildings (%d left)..." % _kit_queue.size()
	if _kit_queue.is_empty():
		stats.kits_ms = Time.get_ticks_msec() - _start_msec
		ChunkBuilder.register_palette()
		TintPalette.freeze()
		TintPalette.texture()
		builder = ChunkBuilder.new(plan)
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
		_unload_far()
	_start_builds()
	_collect_results()
	_run_attach_steps()
	if state == "loading" and _near_chunks_ready():
		state = "ready"
		ready_to_play.emit()
	elif state == "loading":
		_loading_text = "Building the neighbourhood (%d chunks)..." % (_pending.size() + _wanted.size())


static func _rect_distance(c: Vector2i, p: Vector2) -> float:
	var lo := Vector2(c.x * WorldPlan.CHUNK, c.y * WorldPlan.CHUNK)
	var d := Vector2(maxf(maxf(lo.x - p.x, 0.0), p.x - (lo.x + WorldPlan.CHUNK)), maxf(maxf(lo.y - p.y, 0.0), p.y - (lo.y + WorldPlan.CHUNK)))
	return d.length()


func _update_wanted() -> void:
	_wanted.clear()
	var c0 := WorldPlan.chunk_of(_focus_pos)
	var reach := int(ceil(LOAD_RADIUS / WorldPlan.CHUNK)) + 1
	var half_chunks := WorldPlan.CHUNKS / 2
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			var c := Vector2i(c0.x + dx, c0.y + dz)
			if c.x < -half_chunks or c.x >= half_chunks or c.y < -half_chunks or c.y >= half_chunks:
				continue
			var d := _rect_distance(c, _focus_pos)
			if d <= LOAD_RADIUS and not chunks.has(c) and not _pending.has(c):
				_wanted.append([d, c])
	_wanted.sort_custom(func(a, b): return a[0] < b[0])


func _start_builds() -> void:
	while _pending.size() < MAX_BUILDS and not _wanted.is_empty():
		var item: Array = _wanted.pop_front()
		var c: Vector2i = item[1]
		if chunks.has(c) or _pending.has(c):
			continue
		_pending[c] = WorkerThreadPool.add_task(_build_job.bind(c))


func _build_job(c: Vector2i) -> void:
	var data := builder.build(c)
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
		if _pending.has(c):
			WorkerThreadPool.wait_for_task_completion(_pending[c])
			_pending.erase(c)
		stats.built += 1
		stats.build_ms_total += data.stats.build_ms
		stats.build_ms_max = maxf(stats.build_ms_max, data.stats.build_ms)
		if _rect_distance(c, _focus_pos) > UNLOAD_RADIUS:
			continue
		_begin_chunk(c, data)


func _near_chunks_ready() -> bool:
	if not _wanted.is_empty() or not _pending.is_empty() or not _attach_order.is_empty():
		var c0 := WorldPlan.chunk_of(_focus_pos)
		for dz in range(-2, 3):
			for dx in range(-2, 3):
				var c := Vector2i(c0.x + dx, c0.y + dz)
				if _rect_distance(c, _focus_pos) <= READY_RADIUS and (not chunks.has(c) or not chunks[c].ready):
					if c.x >= -WorldPlan.CHUNKS / 2 and c.x < WorldPlan.CHUNKS / 2 and c.y >= -WorldPlan.CHUNKS / 2 and c.y < WorldPlan.CHUNKS / 2:
						return false
	return true


# ---- attaching a chunk (main thread, in small steps) ---------------------------------------------------------------------------------------

func _begin_chunk(c: Vector2i, data: Dictionary) -> void:
	var node := Node3D.new()
	node.name = "C_%d_%d" % [c.x, c.y]
	node.visible = false
	add_child(node)
	var rec := {"c": c, "node": node, "data": data, "steps": [], "ready": false, "tier": -1, "groups": {}, "mm_nodes": [], "shadow_nodes": [], "bodies": []}
	chunks[c] = rec
	var steps: Array = rec.steps
	for group: String in ["ground", "arch", "props"]:
		for key: String in data[group]:
			steps.append(_step_mesh.bind(rec, group, key))
	for m: Dictionary in data.mms:
		steps.append(_step_mm.bind(rec, m))
	for i in data.interiors.size():
		steps.append(_step_interior.bind(rec, i))
	steps.append(_step_occluders.bind(rec))
	steps.append(_step_ground_collision.bind(rec))
	var solid: Array = data.solid
	for i in range(0, solid.size(), 12):
		steps.append(_step_solid.bind(rec, i))
	steps.append(_step_walk.bind(rec))
	steps.append(_step_finish.bind(rec))
	_attach_order.append(rec)
	_attach_order.sort_custom(func(a, b): return _rect_distance(a.c, _focus_pos) < _rect_distance(b.c, _focus_pos))


func _run_attach_steps() -> void:
	var t0 := Time.get_ticks_usec()
	var budget := ATTACH_BUDGET_MS * 1000.0
	if state == "loading":
		budget = 20000.0                   # while loading there is no frame to protect yet
	while not _attach_order.is_empty() and Time.get_ticks_usec() - t0 < budget:
		var rec: Dictionary = _attach_order[0]
		if not is_instance_valid(rec.node):
			_attach_order.pop_front()
			continue
		var step: Callable = (rec.steps as Array).pop_front()
		step.call()
		if (rec.steps as Array).is_empty():
			_attach_order.pop_front()
	stats.attach_ms_max = maxf(stats.attach_ms_max, (Time.get_ticks_usec() - t0) / 1000.0)


func _group(rec: Dictionary, name: String) -> Node3D:
	if not rec.groups.has(name):
		var g := Node3D.new()
		g.name = name
		(rec.node as Node3D).add_child(g)
		rec.groups[name] = g
	return rec.groups[name]


func _step_mesh(rec: Dictionary, group: String, key: String) -> void:
	var batch: MeshBatch = rec.data[group][key]
	if batch.is_empty():
		return
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, batch.to_arrays())
	var mi := MeshInstance3D.new()
	mi.name = key.replace(":", "_")
	mi.mesh = mesh
	mi.material_override = Materials.for_batch(key)
	if group == "ground" or key in ChunkBuilder.NO_SHADOW_KEYS or group == "props":
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	else:
		rec.shadow_nodes.append(mi)
	_group(rec, group).add_child(mi)


func _step_mm(rec: Dictionary, m: Dictionary) -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	if m.grass:
		mm.mesh = VegKit.grass_mesh
	elif TreeKit.meshes.has(m.name):
		mm.mesh = TreeKit.meshes[m.name]
	else:
		return
	mm.instance_count = m.count
	mm.buffer = m.buffer
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "MM_" + String(m.name)
	mmi.multimesh = mm
	mmi.material_override = Materials.foliage_shaded("grass", false) if m.grass else Materials.foliage_shaded("leaf_cluster", true)
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if m.grass:
		_group(rec, "grass").add_child(mmi)
	else:
		rec.shadow_nodes.append(mmi)
		_group(rec, "trees").add_child(mmi)


func _step_interior(rec: Dictionary, index: int) -> void:
	var item: Dictionary = rec.data.interiors[index]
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
	for o: Dictionary in rec.data.occluders:
		var oi := OccluderInstance3D.new()
		oi.occluder = o.occluder
		oi.transform = o.xf
		g.add_child(oi)
	for q: Dictionary in rec.data.quad_occluders:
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
	var hm := HeightMapShape3D.new()
	hm.map_width = ChunkBuilder.CELLS + 1
	hm.map_depth = ChunkBuilder.CELLS + 1
	hm.map_data = rec.data.heightmap
	var cs := CollisionShape3D.new()
	cs.shape = hm
	cs.transform = Transform3D(Basis.from_scale(Vector3(WorldPlan.CHUNK / ChunkBuilder.CELLS, 1.0, WorldPlan.CHUNK / ChunkBuilder.CELLS)),
		Vector3((c.x + 0.5) * WorldPlan.CHUNK, 0.0, (c.y + 0.5) * WorldPlan.CHUNK))
	body.add_child(cs)
	var faces: PackedVector3Array = rec.data.ground_walk
	if faces.size() >= 3:
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(faces)
		var cr := CollisionShape3D.new()
		cr.shape = shape
		body.add_child(cr)
	_group(rec, "colliders").add_child(body)
	rec.bodies.append(body)


func _step_solid(rec: Dictionary, start: int) -> void:
	var list: Array = rec.data.solid
	var body: StaticBody3D = null
	for b in rec.bodies:
		if b.name == "SolidBody":
			body = b
	if body == null:
		body = StaticBody3D.new()
		body.name = "SolidBody"
		body.collision_layer = SOLID_LAYER
		body.collision_mask = 0
		_group(rec, "colliders").add_child(body)
		rec.bodies.append(body)
	for i in range(start, mini(start + 12, list.size())):
		var cs := CollisionShape3D.new()
		cs.shape = list[i].shape
		cs.transform = list[i].xf
		body.add_child(cs)


func _step_walk(rec: Dictionary) -> void:
	var walk: Array = rec.data.walk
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
	rec.bodies.append(body)


func _step_finish(rec: Dictionary) -> void:
	rec.ready = true
	rec.data = null
	(rec.node as Node3D).visible = true
	_apply_tier(rec, _tier_for(rec.c, -1))


# ---- how much of each chunk is shown -------------------------------------------------------------------------------------------------------

func _tier_for(c: Vector2i, current: int) -> int:
	var centre := Vector2((c.x + 0.5) * WorldPlan.CHUNK, (c.y + 0.5) * WorldPlan.CHUNK)
	var d := centre.distance_to(_focus_pos)
	var h := TIER_HYSTERESIS
	if current == 0:
		return 0 if d < TIER0_RADIUS + h else (1 if d < TIER1_RADIUS else 2)
	if current == 1:
		return 0 if d < TIER0_RADIUS else (1 if d < TIER1_RADIUS + h else 2)
	return 0 if d < TIER0_RADIUS else (1 if d < TIER1_RADIUS else 2)


func _update_tiers() -> void:
	for c: Vector2i in chunks:
		var rec: Dictionary = chunks[c]
		if not rec.ready:
			continue
		var t := _tier_for(c, rec.tier)
		if t != rec.tier:
			_apply_tier(rec, t)


func _apply_tier(rec: Dictionary, tier: int) -> void:
	rec.tier = tier
	var g: Dictionary = rec.groups
	if g.has("props"):
		(g.props as Node3D).visible = tier <= 1
	if g.has("grass"):
		(g.grass as Node3D).visible = tier == 0
	if g.has("interiors"):
		(g.interiors as Node3D).visible = tier == 0
	var shadows := GeometryInstance3D.SHADOW_CASTING_SETTING_ON if tier == 0 else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for n: GeometryInstance3D in rec.shadow_nodes:
		n.cast_shadow = shadows


# ---- freeing --------------------------------------------------------------------------------------------------------------------------------

func _unload_far() -> void:
	for c: Vector2i in chunks.keys():
		if _rect_distance(c, _focus_pos) > UNLOAD_RADIUS:
			var rec: Dictionary = chunks[c]
			_attach_order.erase(rec)
			(rec.node as Node3D).queue_free()
			chunks.erase(c)
			stats.freed += 1
			return                                  # one per step, so freeing is spread over frames


# ---- tools and tests -----------------------------------------------------------------------------------------------------------------------

# Build and attach one chunk right now on the calling thread (for tests and tools; never called while playing).
func load_chunk_now(c: Vector2i) -> void:
	if chunks.has(c):
		return
	_begin_chunk(c, builder.build(c))
	var rec: Dictionary = chunks[c]
	_attach_order.erase(rec)
	while not (rec.steps as Array).is_empty():
		var step: Callable = (rec.steps as Array).pop_front()
		step.call()


# Is everything within `radius` of the point built and attached (and nothing more waiting to be)? For tools that teleport around.
func is_area_loaded(p: Vector2, radius: float) -> bool:
	if state != "ready" and state != "loading":
		return false
	if not _attach_order.is_empty() or not _pending.is_empty():
		return false
	var c0 := WorldPlan.chunk_of(p)
	var reach := int(ceil(radius / WorldPlan.CHUNK)) + 1
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			var c := Vector2i(c0.x + dx, c0.y + dz)
			if c.x < -WorldPlan.CHUNKS / 2 or c.x >= WorldPlan.CHUNKS / 2 or c.y < -WorldPlan.CHUNKS / 2 or c.y >= WorldPlan.CHUNKS / 2:
				continue
			if _rect_distance(c, p) <= radius and (not chunks.has(c) or not chunks[c].ready):
				return false
	return true


func status_text() -> String:
	if state != "ready":
		return _loading_text
	return "World: %d chunks (%d building, %d to attach)  build avg %.0f max %.0f ms  attach max %.1f ms" % [chunks.size(), _pending.size(),
		_attach_order.size(), stats.build_ms_total / maxf(stats.built, 1.0), stats.build_ms_max, stats.attach_ms_max]
