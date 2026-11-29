# Draws the world plan as a top-down map (terrain relief, roads, lots, buildings, chunk grid) to shots/plan_map.png, and prints the plan's
# statistics. Needs no display: run with  godot --headless -s res://tools/plan_map.gd  [-- --seed=N --scale=1 --crop=x0,z0,x1,z1]
extends SceneTree

const SCALE_DEFAULT := 1.0

var plan: WorldPlan
var scale_px := 1.0
var origin := Vector2(-WorldPlan.HALF, -WorldPlan.HALF)
var size := Vector2(WorldPlan.HALF * 2.0, WorldPlan.HALF * 2.0)
var image: Image


func _initialize() -> void:
	var seed_value := 1
	var crop := Rect2(origin, size)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--seed="):
			seed_value = int(arg.get_slice("=", 1))
		elif arg.begins_with("--scale="):
			scale_px = float(arg.get_slice("=", 1))
		elif arg.begins_with("--crop="):
			var v := arg.get_slice("=", 1).split(",")
			crop = Rect2(Vector2(float(v[0]), float(v[1])), Vector2(float(v[2]) - float(v[0]), float(v[3]) - float(v[1])))
	origin = crop.position
	size = crop.size
	plan = WorldPlan.new().generate(seed_value)
	print("plan stats: ", plan.stats)
	var w := int(size.x * scale_px)
	var h := int(size.y * scale_px)
	image = Image.create(w, h, false, Image.FORMAT_RGB8)
	_terrain(w, h)
	_water()
	_occupancy()
	_roads()
	_lots()
	_grid()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))
	image.save_png(ProjectSettings.globalize_path("res://shots/plan_map.png"))
	print("saved shots/plan_map.png (%d x %d)" % [w, h])
	quit()


func _px(p: Vector2) -> Vector2:
	return (p - origin) * scale_px


func _terrain(w: int, h: int) -> void:
	var step := maxi(1, int(round(4.0 * scale_px)))
	var cache := {}
	var light := Vector3(-0.6, 0.7, -0.4).normalized()
	for y in range(0, h, step):
		for x in range(0, w, step):
			var p := origin + Vector2(x, y) / scale_px
			var ht := plan.terrain.height(p.x, p.y)
			var n := plan.terrain.normal(p.x, p.y, 2.0)
			var shade := clampf(0.55 + 0.9 * (n.dot(light) - 0.85), 0.25, 1.0)
			var tone := clampf(0.35 + ht * 0.012, 0.2, 0.85)
			var c := Color(0.30 + tone * 0.2, 0.42 + tone * 0.3, 0.26 + tone * 0.15) * shade
			for dy in step:
				for dx in step:
					if x + dx < w and y + dy < h:
						image.set_pixel(x + dx, y + dy, c)


func _occupancy() -> void:
	var occ := plan.occ
	for y in image.get_height():
		for x in image.get_width():
			var p := origin + Vector2(x, y) / scale_px
			var f := occ.at(p.x, p.y)
			if f & OccGrid.ROAD:
				image.set_pixel(x, y, Color(0.35, 0.35, 0.38))
			elif f & OccGrid.BUILDING:
				image.set_pixel(x, y, Color(0.85, 0.35, 0.3))
			elif f & OccGrid.LOT:
				var c := image.get_pixel(x, y)
				image.set_pixel(x, y, c.lerp(Color(0.9, 0.9, 0.5), 0.25))


func _line(a: Vector2, b: Vector2, c: Color) -> void:
	var pa := _px(a)
	var pb := _px(b)
	var n := int(maxf(absf(pb.x - pa.x), absf(pb.y - pa.y))) + 1
	for i in n + 1:
		var p := pa.lerp(pb, float(i) / n)
		if p.x >= 0 and p.y >= 0 and p.x < image.get_width() and p.y < image.get_height():
			image.set_pixelv(Vector2i(p), c)


func _water() -> void:
	if not plan.lake.is_empty():
		var c: Vector2 = plan.lake.c
		var r: float = float(plan.lake.r) * 0.82
		for y in image.get_height():
			for x in image.get_width():
				var p := origin + Vector2(x, y) / scale_px
				if p.distance_to(c) < r and plan.terrain.height(p.x, p.y) < float(plan.lake.level):
					image.set_pixel(x, y, Color(0.2, 0.4, 0.65))
	if not plan.creek.is_empty():
		var cp: PackedVector2Array = plan.creek.pts
		for i in cp.size() - 1:
			_line(cp[i], cp[i + 1], Color(0.3, 0.55, 0.9))
			_line(cp[i] + Vector2(1, 0), cp[i + 1] + Vector2(1, 0), Color(0.3, 0.55, 0.9))


func _roads() -> void:
	for r: Dictionary in plan.net.roads:
		var pts: PackedVector2Array = r.pts
		var col: Color = {"arterial": Color.WHITE, "collector": Color(0.9, 0.9, 0.6), "main": Color(1, 0.6, 0.2), "local": Color(0.75, 0.75, 0.75), "alley": Color(0.5, 0.5, 0.55),
			"service": Color(0.7, 0.55, 0.4), "lane": Color(0.6, 0.5, 0.3), "path": Color(0.4, 0.8, 0.4), "track": Color(0.5, 0.4, 0.3)}.get(r.kind, Color.MAGENTA)
		for i in pts.size() - 1:
			_line(pts[i], pts[i + 1], col)
	for br: Dictionary in plan.bridges:
		var rr: Dictionary = plan.net.roads[br.road]
		for k in range(br.k0, br.k1):
			_line(rr.sec_pos[k], rr.sec_pos[k + 1], Color(1.0, 0.1, 0.9))
	for n: Dictionary in plan.net.nodes:
		var c := _px(n.pos)
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var p := Vector2i(int(c.x) + dx, int(c.y) + dy)
				if p.x >= 0 and p.y >= 0 and p.x < image.get_width() and p.y < image.get_height():
					image.set_pixelv(p, Color(1, 0.2, 0.2) if n.edges.size() >= 3 else Color(0.2, 0.6, 1.0))


func _lots() -> void:
	for l: Dictionary in plan.lots:
		var q: PackedVector2Array = l.quad
		for i in 4:
			_line(q[i], q[(i + 1) % 4], Color(0.95, 0.95, 0.4, 1.0) if l.building != "" else Color(0.6, 0.9, 0.6))
		if l.building != "":
			var fp: Dictionary = l.footprint
			var axis: Vector2 = l.xaxis
			var corners := Geo.rect_corners(fp.centre, axis, fp.hw, fp.hd)
			for i in 4:
				_line(corners[i], corners[(i + 1) % 4], Color(1, 0.2, 0.2))
			if not (l.drive as Dictionary).is_empty():
				var d: Dictionary = l.drive
				var base: Vector2 = (l.origin as Vector2) + axis * float(d.x)
				_line(base, base + (l.face as Vector2) * -float(d.length), Color(0.7, 0.7, 0.7))


func _grid() -> void:
	var c := Color(1, 1, 1, 0.25)
	for i in range(-10, 11):
		var v := i * WorldPlan.CHUNK
		_line(Vector2(v, origin.y), Vector2(v, origin.y + size.y), c)
		_line(Vector2(origin.x, v), Vector2(origin.x + size.x, v), c)
