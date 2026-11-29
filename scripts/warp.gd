# Fast travel between the places of the world (`plan.places`): a short menu, a fade to black, an arrival on safe ground facing the right way, and a
# wait until the ground at the other end has loaded. It is a dev warp for crossing a world too big to walk when there is no PC to hand, and a
# fast-travel hook for any game built on it: `warp_to(id)` does the same without the menu, and the signals say when you left and when you are there.
#
# Controls (the walking and turning controls are untouched; while the menu is open they are paused):
#   headset   Y on the left controller opens and closes the list; the right stick up or down chooses; A on the right controller goes; B closes.
#   keyboard  T opens and closes it; the up and down arrows (or W and S) choose; Enter or Space go; Esc closes.
class_name Warp
extends Node3D

signal moved(place: Dictionary)     # you have just been put down at the place (the screen is black)
signal arrived(place: Dictionary)   # the ground is there, the screen is clear and you can walk

const FADE_OUT := 0.2
const FADE_IN := 0.35
const LOAD_RADIUS := 45.0           # how much of the destination must be built all the way before the screen clears
const FAR_RADIUS := 150.0           # and how much of the land beyond it at least in outline
const LOAD_TIMEOUT := 10.0          # but never wait longer than this
const ROWS := 9                     # how many places the list shows at once
const STICK_ON := 0.6
const REPEAT_FIRST := 0.4
const REPEAT_NEXT := 0.18
const BODY_RADIUS := 0.28           # the player's body, as in main.gd
const BODY_HEIGHT := 1.6
const BODY_LIFT := 0.3
const STEP_REACH := 0.45
const STEP_DROP := 0.8

enum {IDLE, FADING_OUT, LOADING, FADING_IN}

var world: World
var rig: Node3D
var camera: Camera3D
var menu_open := false
var busy := false                   # a warp is under way
var index := 0                      # the highlighted place
var state := IDLE

var _panel: Label3D
var _status: Label3D
var _fade: MeshInstance3D
var _fade_material: StandardMaterial3D
var _t := 0.0
var _target: Dictionary = {}
var _y_held := false
var _a_held := false
var _b_held := false
var _keys_held := {}
var _stick_dir := 0
var _repeat := 0.0
var _capsule: CapsuleShape3D
var _prewarm := 3


func _init(world_: World, rig_: Node3D, camera_: Camera3D) -> void:
	world = world_
	rig = rig_
	camera = camera_
	name = "Warp"
	_capsule = CapsuleShape3D.new()
	_capsule.radius = BODY_RADIUS
	_capsule.height = BODY_HEIGHT


func _ready() -> void:
	_panel = Label3D.new()
	_panel.name = "WarpMenu"
	_panel.top_level = true                       # it hangs in the world where it was opened, so your head can move round it
	_panel.pixel_size = 0.0011
	_panel.font_size = 40
	_panel.outline_size = 10
	_panel.no_depth_test = true
	_panel.render_priority = 30
	_panel.modulate = Color(1.0, 0.95, 0.8)
	_panel.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_panel.visible = false
	add_child(_panel)
	# the fade: a black quad right in front of the eyes, only there while it is needed
	_fade_material = StandardMaterial3D.new()
	_fade_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_fade_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_fade_material.albedo_color = Color(0.0, 0.0, 0.0, 0.0)
	_fade_material.no_depth_test = true
	_fade_material.render_priority = 127
	_fade_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	var quad := QuadMesh.new()
	quad.size = Vector2(3.0, 3.0)
	_fade = MeshInstance3D.new()
	_fade.name = "WarpFade"
	_fade.mesh = quad
	_fade.material_override = _fade_material
	_fade.position = Vector3(0.0, 0.0, -0.15)
	_fade.visible = true                          # drawn once, clear, so its shader is compiled now and the first fade does not hitch
	_fade.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	camera.add_child(_fade)
	# while the screen is black and the ground is loading, say where you are going
	_status = Label3D.new()
	_status.name = "WarpStatus"
	_status.pixel_size = 0.0012
	_status.font_size = 40
	_status.outline_size = 12
	_status.no_depth_test = true
	_status.render_priority = 127
	_status.modulate = Color(1.0, 0.95, 0.8)
	_status.position = Vector3(0.0, 0.0, -1.0)
	_status.visible = false
	camera.add_child(_status)


# ---- the places ----------------------------------------------------------------------------------------------------------------------------

func places() -> Array:
	return world.plan.places if world.plan != null else []


# Goes to a place by id (see plan.places). False if there is no such place or a warp is already under way.
func warp_to(id: String) -> bool:
	if busy:
		return false
	var place := world.plan.place_by_id(id) if world.plan != null else {}
	if place.is_empty():
		return false
	menu_open = false
	_panel.visible = false
	_target = place
	busy = true
	state = FADING_OUT
	_t = 0.0
	_fade.visible = true
	return true


# ---- the menu ------------------------------------------------------------------------------------------------------------------------------

func open_menu() -> void:
	if busy or places().is_empty():
		return
	menu_open = true
	index = clampi(index, 0, places().size() - 1)
	# it hangs a metre in front of you, a little below the eyes, facing them
	var forward := -camera.global_basis.z
	forward.y = 0.0
	forward = forward.normalized() if forward.length() > 0.01 else Vector3.FORWARD
	var at := camera.global_position + forward * 1.0 + Vector3(0.0, -0.05, 0.0)
	_panel.global_position = at
	_panel.look_at(at + (at - camera.global_position), Vector3.UP)      # Label3D reads from its +z side, so its -z points away from you
	_refresh()
	_panel.visible = true


func close_menu() -> void:
	menu_open = false
	_panel.visible = false


func move_selection(step: int) -> void:
	var n := places().size()
	if n == 0:
		return
	index = wrapi(index + step, 0, n)
	_refresh()


func confirm() -> void:
	var list := places()
	if menu_open and index < list.size():
		warp_to(list[index].id)


# The text of the list: a window of ROWS places round the highlighted one, with the distance to each.
func menu_text() -> String:
	var list := places()
	var lines := PackedStringArray(["WARP   stick: choose   A: go   B: close"])
	if list.is_empty():
		return lines[0]
	var first := clampi(index - ROWS / 2, 0, maxi(list.size() - ROWS, 0))
	var here := Vector2(camera.global_position.x, camera.global_position.z)
	for i in range(first, mini(first + ROWS, list.size())):
		var p: Dictionary = list[i]
		var metres := here.distance_to(p.pos)
		var far := ("%.1f km" % (metres / 1000.0)) if metres >= 1000.0 else ("%d m" % int(round(metres)))
		lines.append("%s %s   %s" % [">" if i == index else " ", p.name, far])
	if list.size() > ROWS:
		lines.append("   (%d of %d)" % [index + 1, list.size()])
	return "\n".join(lines)


func _refresh() -> void:
	_panel.text = menu_text()


# ---- input ---------------------------------------------------------------------------------------------------------------------------------

# A button press seen this frame (edge-detected).
func _pressed(down: bool, key: String) -> bool:
	var was: bool = _keys_held.get(key, false)
	_keys_held[key] = down
	return down and not was


# Reads the controllers. Returns true while the menu is open or a warp is under way, when the caller should leave walking and turning alone.
func read_vr(left: XRController3D, right: XRController3D, dt: float) -> bool:
	if _pressed(left.is_button_pressed("by_button"), "y"):
		if menu_open:
			close_menu()
		else:
			open_menu()
	var go := _pressed(right.is_button_pressed("ax_button"), "a")
	var back := _pressed(right.is_button_pressed("by_button"), "b")
	if menu_open:
		_select_by_stick(right.get_vector2("primary").y, dt)
		if go:
			confirm()
		elif back:
			close_menu()
	return menu_open or busy


# The keyboard version, for the flat screen.
func read_keys(dt: float) -> bool:
	if _pressed(Input.is_key_pressed(KEY_T), "t"):
		if menu_open:
			close_menu()
		else:
			open_menu()
	var go := _pressed(Input.is_key_pressed(KEY_ENTER) or Input.is_key_pressed(KEY_SPACE), "go")
	var back := _pressed(Input.is_key_pressed(KEY_ESCAPE), "esc")
	if menu_open:
		var axis := float(Input.is_key_pressed(KEY_UP) or Input.is_key_pressed(KEY_W)) - float(Input.is_key_pressed(KEY_DOWN) or Input.is_key_pressed(KEY_S))
		_select_by_stick(axis, dt)
		if go:
			confirm()
		elif back:
			close_menu()
	return menu_open or busy


# Up or down on a stick moves the highlight, and keeps moving while it is held.
func _select_by_stick(axis: float, dt: float) -> void:
	var dir := 0
	if axis > STICK_ON:
		dir = -1
	elif axis < -STICK_ON:
		dir = 1
	if dir == 0:
		_stick_dir = 0
		return
	if dir != _stick_dir:
		_stick_dir = dir
		_repeat = REPEAT_FIRST
		move_selection(dir)
		return
	_repeat -= dt
	if _repeat <= 0.0:
		_repeat = REPEAT_NEXT
		move_selection(dir)


# ---- the warp itself ---------------------------------------------------------------------------------------------------------------------

func _process(delta: float) -> void:
	if _prewarm > 0:
		_prewarm -= 1
		if _prewarm == 0 and state == IDLE:
			_fade.visible = false
	match state:
		FADING_OUT:
			_t += delta
			_set_fade(minf(_t / FADE_OUT, 1.0))
			if _t >= FADE_OUT:
				_move()
				state = LOADING
				_t = 0.0
				_status.text = "Going to %s..." % _target.name
				_status.visible = true
		LOADING:
			_t += delta
			var pos: Vector2 = _target.pos
			if world.is_ground_ready(pos, LOAD_RADIUS, FAR_RADIUS) or _t > LOAD_TIMEOUT:
				_settle()
				state = FADING_IN
				_t = 0.0
				_status.visible = false
		FADING_IN:
			_t += delta
			_set_fade(1.0 - minf(_t / FADE_IN, 1.0))
			if _t >= FADE_IN:
				state = IDLE
				busy = false
				_fade.visible = false
				arrived.emit(_target)


func _set_fade(alpha: float) -> void:
	_fade_material.albedo_color = Color(0.0, 0.0, 0.0, alpha)


# Puts you down at the place, your head over its standing spot, looking the way it says.
func _move() -> void:
	var pos: Vector2 = _target.pos
	var ground := float(_target.y) + 0.15           # roads lie 10 cm above their bed; the floor-following refines this once the ground is built
	# turn first (about your head, as walking round does), then slide so the head is over the spot
	var look := Vector3((_target.facing as Vector2).x, 0.0, (_target.facing as Vector2).y)
	var forward := -camera.global_basis.z
	forward.y = 0.0
	if forward.length() > 0.01 and look.length() > 0.01:
		var angle := forward.normalized().signed_angle_to(look.normalized(), Vector3.UP)
		var pivot := camera.global_position
		rig.global_position = pivot + (rig.global_position - pivot).rotated(Vector3.UP, angle)
		rig.rotate_y(angle)
	rig.global_position += Vector3(pos.x - camera.global_position.x, 0.0, pos.y - camera.global_position.z)
	rig.global_position.y = ground
	moved.emit(_target)


# Once the ground has loaded: if your body is inside something (a tree, a prop), step out to the nearest free spot (within 4 m) with floor under it,
# and stand on that floor.
func _settle() -> void:
	var space := get_world_3d().direct_space_state
	var head := Vector3(camera.global_position.x, 0.0, camera.global_position.z)
	for ring in 9:
		var count := maxi(1, ring * 6)
		for k in count:
			var off := Vector3.ZERO if ring == 0 else Vector3(cos(TAU * k / count), 0.0, sin(TAU * k / count)) * (float(ring) * 0.5)
			var floor_y: Variant = _floor_at(space, head + off, rig.global_position.y)
			if floor_y == null:
				continue
			var shape_query := PhysicsShapeQueryParameters3D.new()
			shape_query.shape = _capsule
			shape_query.transform = Transform3D(Basis(), Vector3(head.x + off.x, float(floor_y) + BODY_LIFT + BODY_HEIGHT * 0.5, head.z + off.z))
			shape_query.collision_mask = World.SOLID_LAYER
			if space.intersect_shape(shape_query, 1).is_empty():
				rig.global_position += off
				rig.global_position.y = float(floor_y)
				return


# The height of the floor under a point, looked for the way the player's feet look: from a step above where they are to a step below.
func _floor_at(space: PhysicsDirectSpaceState3D, xz: Vector3, feet: float) -> Variant:
	var from := Vector3(xz.x, feet + STEP_REACH + 0.6, xz.z)
	var query := PhysicsRayQueryParameters3D.create(from, from + Vector3(0.0, -(STEP_REACH + 0.6 + STEP_DROP + 0.6), 0.0), World.WALK_LAYER)
	var hit := space.intersect_ray(query)
	return null if hit.is_empty() else float(hit.position.y)
