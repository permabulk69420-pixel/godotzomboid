# The open world: you stand on Maple Street at golden hour and can walk anywhere in a streamed, generated town, and into the houses.
# In a headset (OpenXR, Quest) you have hands on the controllers; the left stick walks (click it in to sprint, until you let the stick
# go) and the right stick turns. A performance readout sits on your left wrist like a watch; click both sticks to hide or show it. Y on the left
# controller opens a list of places to warp to (see scripts/warp.gd); on a flat screen that is T. X on the left controller (N on a keyboard) steps
# through the times of day (scripts/sky_cycle.gd).
# On a flat screen the camera stands where you would: WASD walks (Shift sprints), Q/E or the arrow keys turn.
extends Node3D

const REFRESH_RATE := 72.0          # SpaceWarp needs a display rate it can evenly halve (72 Hz display / 36 fps render)
const RENDER_SCALE := 1.0           # headset render resolution as a multiple of the Quest's recommended size, per eye
const MOVE_SPEED := 1.6             # m/s walking
const SPRINT_SPEED := 3.6           # m/s sprinting
const TURN_SPEED := deg_to_rad(110.0)
const STICK_DEADZONE := 0.2
const BODY_RADIUS := 0.28           # your body, for bumping into houses, fences and bins
const BODY_HEIGHT := 1.6
const BODY_LIFT := 0.3              # it floats this far off the floor, so kerbs, steps and porches do not stop you
const STEP_REACH := 0.45            # how far above your feet the floor is looked for (just over a step)
const STEP_DROP := 0.8              # and how far below
const EYE_HEIGHT := 1.62            # flat-screen camera height
const WORLD_SEED := 1
const FOG_OUTSIDE := 0.004          # fog density outdoors; it fades to nothing when you are inside a house (it hazed the rooms)
const START := Vector3(-70.0, 0.0, 1.5)    # on Maple Street, facing east along it

var vr := false
var rig: Node3D
var camera: Camera3D
var left_controller: XRController3D
var right_controller: XRController3D
var body: CharacterBody3D
var world: World
var loading_label: Label3D
var world_ready := false
var space_warp: Object = null       # OpenXRFbSpaceWarpExtension singleton, if the runtime and build support it
var overlay: Label3D
var overlay_timer := 0.0
var overlay_combo_held := false
var hands: VrHands
var warp: Warp
var sun: DirectionalLight3D
var sky_material: ProceduralSkyMaterial
var hour := SkyCycle.HOUR_DEFAULT      # the time of day; the game starts in the golden hour and nothing changes it unless you ask (X, or N on a keyboard)
var fog_scale := 1.0
var time_key_held := false
var sprinting := false
var sprint_click_held := false
var sprint_moved := false
var environment: Environment
var indoors := false


func _ready() -> void:
	vr = _start_xr()
	_build_environment()
	world = World.new(WORLD_SEED)
	add_child(world)

	if vr:
		rig = XROrigin3D.new()
		camera = XRCamera3D.new()
		left_controller = _make_controller(&"left_hand")
		right_controller = _make_controller(&"right_hand")
		rig.add_child(left_controller)
		rig.add_child(right_controller)
	else:
		rig = Node3D.new()
		camera = Camera3D.new()
		camera.position = Vector3(0.0, EYE_HEIGHT, 0.0)
	rig.name = "Rig"
	rig.position = START
	rig.rotation.y = -PI * 0.5
	add_child(rig)
	camera.name = "Camera"
	camera.fov = 72.0
	camera.near = 0.05
	camera.far = 400.0
	camera.current = true
	rig.add_child(camera)
	world.focus = camera
	world.ready_to_play.connect(_on_world_ready)
	loading_label = _make_loading_label()
	camera.add_child(loading_label)
	if vr:
		hands = VrHands.new({"left": left_controller, "right": right_controller})
	overlay = _make_overlay()
	if vr:
		# on the left wrist, facing up off the back of the hand, like a watch
		overlay.position = Vector3(0.0, 0.03, 0.11)
		overlay.rotation = Vector3(deg_to_rad(-70.0), 0.0, 0.0)
		left_controller.add_child(overlay)
	else:
		overlay.position = Vector3(-0.35, 0.2, -0.7)
		camera.add_child(overlay)
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)

	# your body: a capsule that only looks at solid things and is moved by hand in _slide()
	body = CharacterBody3D.new()
	body.name = "Body"
	body.collision_layer = 0
	body.collision_mask = World.SOLID_LAYER
	body.motion_mode = CharacterBody3D.MOTION_MODE_FLOATING
	var capsule := CapsuleShape3D.new()
	capsule.radius = BODY_RADIUS
	capsule.height = BODY_HEIGHT
	var shape := CollisionShape3D.new()
	shape.shape = capsule
	body.add_child(shape)
	add_child(body)
	# fast travel between the places of the world (Y on the left controller, or T on the keyboard, opens the list)
	warp = Warp.new(world, rig, camera)
	warp.moved.connect(func(_place: Dictionary) -> void: _skip_space_warp_frame())
	add_child(warp)

	if vr and Engine.has_singleton("OpenXRFbSpaceWarpExtension"):
		# Application SpaceWarp: the runtime renders real frames at half rate and fills in the rest. It needs the play space to hold
		# still between frames, so locomote() tells it to skip a frame whenever you walk or turn.
		space_warp = Engine.get_singleton("OpenXRFbSpaceWarpExtension")
		if space_warp.has_method("set_space_warp_enabled"):
			space_warp.set_space_warp_enabled(true)
		else:
			space_warp = null
	print("Godot Zomboid ready%s" % (" · headset" if vr else ""))


func _on_world_ready() -> void:
	world_ready = true
	loading_label.visible = false
	print("Godot Zomboid world ready (%d chunks around you, plan %.0f ms)" % [world.chunks.size(), world.stats.plan_ms])


static func _make_loading_label() -> Label3D:
	var label := Label3D.new()
	label.name = "Loading"
	label.text = "Loading..."
	label.pixel_size = 0.0012
	label.font_size = 40
	label.outline_size = 12
	label.no_depth_test = true
	label.render_priority = 20
	label.modulate = Color(1.0, 0.95, 0.8)
	label.position = Vector3(0.0, 0.0, -1.2)
	return label


func _process(delta: float) -> void:
	var dt := minf(delta, 0.05)
	if not world_ready:
		loading_label.text = world.loading_text() if world.loading_text() != "" else "Loading..."
		if vr:
			hands.update(dt)
		return
	var move := Vector2.ZERO
	var turn := 0.0
	if vr:
		var both_sticks_clicked := left_controller.is_button_pressed("primary_click") and right_controller.is_button_pressed("primary_click")
		if both_sticks_clicked and not overlay_combo_held:
			overlay.visible = not overlay.visible
		overlay_combo_held = both_sticks_clicked
		move = stick_value(left_controller.get_vector2("primary"))
		turn = stick_value(right_controller.get_vector2("primary")).x
		# sprint: click the left stick in; it lasts until you let the stick go back to the middle
		var clicked := left_controller.is_button_pressed("primary_click")
		if clicked and not sprint_click_held and not both_sticks_clicked:
			sprinting = true
			sprint_moved = false
		sprint_click_held = clicked
		if move.length() > 0.3:
			sprint_moved = true
		elif move.length() < 0.1 and sprint_moved:
			sprinting = false                 # the stick came back to the middle after running
		hands.update(dt)
	else:
		move = Vector2(float(Input.is_key_pressed(KEY_D)) - float(Input.is_key_pressed(KEY_A)),
			float(Input.is_key_pressed(KEY_W)) - float(Input.is_key_pressed(KEY_S)))
		turn = float(Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_RIGHT)) - float(Input.is_key_pressed(KEY_Q) or Input.is_key_pressed(KEY_LEFT))
		sprinting = Input.is_key_pressed(KEY_SHIFT)
	if warp.read_vr(left_controller, right_controller, dt) if vr else warp.read_keys(dt):
		move = Vector2.ZERO                  # the warp menu has the sticks while it is open, and nothing moves you while a warp is under way
		turn = 0.0
		sprinting = false
	var time_key := left_controller.is_button_pressed("ax_button") if vr else Input.is_key_pressed(KEY_N)
	if time_key and not time_key_held and not warp.busy and not warp.menu_open:
		set_hour(SkyCycle.next_preset(hour))             # X on the left controller (N on a keyboard) steps through the day
	time_key_held = time_key
	locomote(move, turn, dt)
	var fog_target := 0.0 if indoors else FOG_OUTSIDE * fog_scale
	environment.fog_density = move_toward(environment.fog_density, fog_target, FOG_OUTSIDE * dt * 1.5)
	overlay_timer -= delta
	if overlay.visible and overlay_timer <= 0.0:
		overlay_timer = 0.5
		overlay.text = _overlay_text()


# Lights the world for an hour of the day (0..24); see scripts/sky_cycle.gd.
func set_hour(h: float) -> void:
	hour = fposmod(h, 24.0)
	fog_scale = SkyCycle.apply(hour, sun, sky_material, environment)


# A thumbstick reading with its dead zone taken out (so it rests at exactly zero and ramps up from there).
static func stick_value(raw: Vector2) -> Vector2:
	var length := raw.length()
	if length < STICK_DEADZONE:
		return Vector2.ZERO
	return raw / length * minf(1.0, (length - STICK_DEADZONE) / (1.0 - STICK_DEADZONE))


# Walk (move.y forward, move.x right, relative to where you are looking) and turn (+ is right). Turning pivots on your head.
func locomote(move: Vector2, turn: float, dt: float) -> void:
	if absf(turn) > 0.001 or move.length() > 0.001:
		_skip_space_warp_frame()
	if absf(turn) > 0.001:
		var angle := -turn * TURN_SPEED * dt
		var pivot := camera.global_position
		rig.global_position = pivot + (rig.global_position - pivot).rotated(Vector3.UP, angle)
		rig.rotate_y(angle)
	if move.length() > 0.001:
		var forward := -camera.global_basis.z
		forward.y = 0.0
		var right := camera.global_basis.x
		right.y = 0.0
		var heading := (forward.normalized() * move.y + right.normalized() * move.x) if forward.length() > 0.01 else Vector3.ZERO
		rig.global_position += _slide(heading * (SPRINT_SPEED if sprinting else MOVE_SPEED) * dt)
	_follow_ground(dt)


# Your height follows whatever floor is under your head: the road, footpaths, porches and house floors (the walkable layer).
func _follow_ground(dt: float) -> void:
	var from := Vector3(camera.global_position.x, rig.global_position.y + STEP_REACH, camera.global_position.z)
	var query := PhysicsRayQueryParameters3D.create(from, from + Vector3(0.0, -(STEP_REACH + STEP_DROP), 0.0), World.WALK_LAYER)
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return
	indoors = hit.collider is Node and (hit.collider as Node).is_in_group("house_floor")
	var ground: float = hit.position.y
	if absf(ground - rig.global_position.y) > 0.0005:
		rig.global_position.y = lerpf(rig.global_position.y, ground, 1.0 - exp(-14.0 * dt))


# Moves your body through the street's solid things and returns how far it really got, sliding along walls instead of sticking.
func _slide(motion: Vector3) -> Vector3:
	body.global_position = Vector3(camera.global_position.x, rig.global_position.y + BODY_LIFT + BODY_HEIGHT * 0.5, camera.global_position.z)
	var start := body.global_position
	for i in 3:
		var hit := body.move_and_collide(motion)
		if hit == null:
			break
		motion = hit.get_remainder().slide(hit.get_normal())
		motion.y = 0.0
		if motion.length() < 0.0005:
			break
	return body.global_position - start


func _skip_space_warp_frame() -> void:
	if space_warp != null and space_warp.has_method("skip_space_warp_frame"):
		space_warp.skip_space_warp_frame()


# ---- light and air ----------------------------------------------------------------------------------------------------------------

# Golden hour: a low warm sun, a soft sky, and a warm haze that swallows the far end of the street.
func _build_environment() -> void:
	sky_material = ProceduralSkyMaterial.new()
	sky_material.sky_top_color = Color(0.30, 0.47, 0.72)
	sky_material.sky_horizon_color = Color(0.86, 0.78, 0.68)
	sky_material.ground_horizon_color = Color(0.76, 0.71, 0.63)      # close to the fog's colour, so past the last far chunk the land fades into haze
	sky_material.ground_bottom_color = Color(0.50, 0.47, 0.42)
	sky_material.sun_angle_max = 20.0
	var sky := Sky.new()
	sky.sky_material = sky_material

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	# ambient light: half from the sky, half a neutral warm grey. Pure sky light tints surfaces by which way they face (floors blue
	# from the sky above, ceilings brown from the ground below), which looked wrong indoors.
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 0.5
	env.ambient_light_color = Color(0.78, 0.76, 0.72)
	env.ambient_light_energy = 1.0
	# no sky reflections: indoors they turned every floor blue (nothing tells the renderer the sky is hidden), and they cost on the Quest
	env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_exposure = 1.0
	env.fog_enabled = true
	env.fog_light_color = Color(0.82, 0.76, 0.68)
	env.fog_density = FOG_OUTSIDE
	env.fog_sky_affect = 0.1
	environment = env
	var world := WorldEnvironment.new()
	world.name = "Environment"
	world.environment = env
	add_child(world)

	sun = DirectionalLight3D.new()
	sun.name = "Sun"
	sun.light_color = Color(1.0, 0.86, 0.70)
	sun.light_energy = 1.3
	sun.rotation_degrees = Vector3(-14.0, -120.0, 0.0)   # low in the sky, behind you and to the side as you look down the street
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 40.0
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	add_child(sun)


# ---- headset ----------------------------------------------------------------------------------------------------------------------

static func _make_overlay() -> Label3D:
	var label := Label3D.new()
	label.name = "Overlay"
	label.pixel_size = 0.0002
	label.font_size = 30
	label.outline_size = 10
	label.no_depth_test = true
	label.render_priority = 10
	label.modulate = Color(0.75, 1.0, 0.75)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	label.double_sided = false
	return label


var _fps_history: Array[float] = []


func _overlay_text() -> String:
	var lines: PackedStringArray = []
	var fps := Engine.get_frames_per_second()
	_fps_history.append(fps)
	if _fps_history.size() > 20:                  # the last 10 seconds (it updates twice a second)
		_fps_history.pop_front()
	lines.append("FPS %d   (low %d over 10 s)" % [fps, _fps_history.min()])
	var xr := XRServer.find_interface("OpenXR")
	if vr and xr != null and xr.is_initialized():
		var warp := "on" if space_warp != null else "off"
		lines.append("Display %.0f Hz   SpaceWarp %s" % [float(xr.get("display_refresh_rate")), warp])
		var eye := xr.get_render_target_size()
		lines.append("Eye %d x %d   foveation %d" % [eye.x, eye.y, int(xr.get("foveation_level"))])
	var rid := get_viewport().get_viewport_rid()
	var cpu := RenderingServer.viewport_get_measured_render_time_cpu(rid) + RenderingServer.get_frame_setup_time_cpu()
	var gpu := RenderingServer.viewport_get_measured_render_time_gpu(rid)
	lines.append("CPU %.1f ms  GPU %.1f ms  game %.1f ms" % [cpu, gpu, Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0])
	lines.append("Draw calls %d   objects %d" % [
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME)])
	lines.append("Triangles %dk   occlusion %s" % [int(RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME) / 1000),
		"on" if get_viewport().use_occlusion_culling else "off"])
	lines.append("%s%s  at %.0f, %.0f   %s" % ["indoors" if indoors else "outdoors", "  sprint" if sprinting else "", rig.global_position.x, rig.global_position.z, SkyCycle.label(hour)])
	lines.append(world.status_text())
	return "\n".join(lines)


# Starts OpenXR if there is a headset to talk to. Returns false (and plays on a flat screen) if there is not.
func _start_xr() -> bool:
	var xr := XRServer.find_interface("OpenXR")
	if xr == null:
		return false
	if not xr.is_initialized() and not xr.initialize():
		return false
	get_viewport().use_xr = true
	xr.set("render_target_size_multiplier", RENDER_SCALE)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)   # the headset sets the pace
	if xr.has_method("get_available_display_refresh_rates"):
		var rates = xr.call("get_available_display_refresh_rates")
		if rates is Array and REFRESH_RATE in rates:
			xr.set("display_refresh_rate", REFRESH_RATE)
	return true


static func _make_controller(tracker: StringName) -> XRController3D:
	var controller := XRController3D.new()
	controller.tracker = tracker
	controller.pose = &"grip"
	controller.name = String(tracker)
	return controller
