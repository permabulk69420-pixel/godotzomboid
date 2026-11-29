# Builds sample chunks of the world, far and near, with no screen: one for each kind of place (old suburb, downtown, apartments, the
# strip, industry, farmland, the church on the hill, the lake and the ponds, woods, the bridge, the park). Checks that the pieces a chunk is made of
# are all there and sensible: geometry within budget, collision for every building, a ground that is the same height on both sides of a
# chunk border, and that building the same chunk twice gives the same result.
# Run with  godot --headless -s res://tests/world_chunks.gd   (CI also fails the build on any SCRIPT ERROR in the output)
extends SceneTree

const SPOTS := {
	"old suburb": Vector2(-70, 0), "downtown": Vector2(330, -20), "apartments": Vector2(345, 130), "strip": Vector2(500, 100),
	"industry": Vector2(350, 330), "farmland": Vector2(-330, 335), "church": Vector2(-85, -400), "cabins": Vector2(484, -290),
	"school": Vector2(390, -100), "woods": Vector2(-500, 100), "conifers": Vector2(-150, -560), "bridge": Vector2(205, -14),
	"park": Vector2(190, 0), "lake": Vector2(400, -410), "estates": Vector2(-400, -430),
	"park pond": Vector2(200, -115), "farm pond": Vector2(-250, 430), "woods pond": Vector2(-450, 100), "hill pond": Vector2(100, -390),
}
const MAX_FAR_TRIS := 90000
const MAX_NEAR_TRIS := 420000

var failures := 0


func _initialize() -> void:
	BuildingCatalog.load_all()
	TreeKit.load_all()
	VegKit.make()
	PropKit.load_all()
	Materials.average_linear("lawn")
	var plan := WorldPlan.new().generate(1)
	# every kit this world uses, on the main thread as the game does it, then the palette is frozen
	var keys := {}
	for lot: Dictionary in plan.lots:
		if lot.building != "":
			keys[lot.building] = true
	for key: String in keys:
		var kit := BuildingKit.preload_kit(key)
		check(kit.ext.size() > 0 and kit.lod.size() > 0, "'%s' has an exterior and a low-poly hull" % key)
		check(kit.solid != null and kit.walk != null, "'%s' has solid and walkable collision" % key)
		check(kit.interior != null and (kit.interior_names as PackedStringArray).size() > 0, "'%s' has an interior" % key)
		check(kit.occluder != null, "'%s' has an occluder" % key)
		for surface: String in kit.ext:
			check(surface in ["ext_wall", "roof", "trim", "porch", "garage_door", "door", "awning", "sign", "metal"], "'%s' exterior surface '%s' is one the chunk builder knows" % [key, surface])
	ChunkBuilder.register_palette()
	TintPalette.freeze()
	ChunkBuilder.keep_batches = true
	var builder := ChunkBuilder.new(plan)
	var totals := {"far": 0, "near": 0}
	for label: String in SPOTS:
		var p: Vector2 = SPOTS[label]
		var c := WorldPlan.chunk_of(p)
		var far := builder.build(c, ChunkBuilder.PART_FAR)
		var near := builder.build(c, ChunkBuilder.PART_NEAR)
		_check_far(label, far)
		_check_near(label, near, plan, c)
		totals.far += int(far.stats.triangles)
		totals.near += int(near.stats.triangles)
		# the same chunk built again is the same chunk
		var far2 := builder.build(c, ChunkBuilder.PART_FAR)
		var near2 := builder.build(c, ChunkBuilder.PART_NEAR)
		check(far2.stats.triangles == far.stats.triangles and far2.far_tree_count == far.far_tree_count, "%s: far part is reproducible" % label)
		check(near2.stats.triangles == near.stats.triangles and near2.solid.size() == near.solid.size() and near2.mms.size() == near.mms.size(),
			"%s: near part is reproducible" % label)
		print("  %-11s chunk %s  far %5dk tris %3d trees | near %5dk tris, %3d solids, %d buildings, %d MultiMeshes | build %.0f + %.0f ms" % [label, c,
			far.stats.triangles / 1000, far.far_tree_count, near.stats.triangles / 1000, near.solid.size(), near.interiors.size(), near.mms.size(),
			far.stats.build_ms, near.stats.build_ms])
	# every pond has its invisible wall where the water is deeper than the knees (the chunk holding its middle)
	for w: Dictionary in plan.waters:
		var wc := WorldPlan.chunk_of(w.c)
		var wnear := builder.build(wc, ChunkBuilder.PART_NEAR)
		check(wnear.has("lake_shape"), "%s has a wading wall in its chunk" % w.name)
	_check_seams(builder, plan)
	print("world_chunks: %d chunks built, %dk far + %dk near triangles" % [SPOTS.size(), totals.far / 1000, totals.near / 1000])
	if failures == 0:
		print("world_chunks: all good")
	quit(1 if failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", what)


func _check_far(label: String, far: Dictionary) -> void:
	check(far.stats.triangles <= MAX_FAR_TRIS, "%s: far part within budget (%d triangles)" % [label, far.stats.triangles])
	check(far.meshes.size() >= 1, "%s: far part has a ground mesh" % label)
	for m: Dictionary in far.meshes:
		check((m.mesh as ArrayMesh).get_surface_count() == 1, "%s: far mesh '%s' is one surface (one draw call)" % [label, m.key])
	if far.has("far_mm"):
		var mm: MultiMesh = far.far_mm
		check(mm.instance_count == far.far_tree_count and mm.buffer.size() == far.far_tree_count * 12, "%s: far trees are a consistent MultiMesh" % label)


func _check_near(label: String, near: Dictionary, plan: WorldPlan, c: Vector2i) -> void:
	check(near.stats.triangles <= MAX_NEAR_TRIS, "%s: near part within budget (%d triangles)" % [label, near.stats.triangles])
	check(near.has("height_shape") and (near.height_shape as HeightMapShape3D).map_width == ChunkBuilder.CELLS + 1, "%s: ground collision is a heightmap" % label)
	check((near.heightmap as PackedFloat32Array).size() == (ChunkBuilder.CELLS + 1) * (ChunkBuilder.CELLS + 1), "%s: heightmap has every sample" % label)
	for h in near.heightmap:
		check(is_finite(h), "%s: heights are finite" % label)
		break
	# one mesh per material, no more
	var groups := {}
	for m: Dictionary in near.meshes:
		var id := "%s/%s" % [m.group, m.key]
		check(not groups.has(id), "%s: one mesh for %s" % [label, id])
		groups[id] = true
		check((m.mesh as ArrayMesh).get_surface_count() == 1, "%s: near mesh %s is one surface" % [label, id])
	for m: Dictionary in near.mms:
		if m.has("mm"):
			var mm: MultiMesh = m.mm
			check(mm.instance_count == m.count and mm.instance_count > 0, "%s: MultiMesh '%s' has its instances" % [label, m.name])
	# every building in the chunk has its collision and its interior
	var items: Dictionary = plan.chunk_items.get(c, {"lots": []})
	var buildings := 0
	for id: int in items.lots:
		if plan.lots[id].building != "":
			buildings += 1
	check(near.interiors.size() == buildings, "%s: every building has its interior (%d of %d)" % [label, near.interiors.size(), buildings])
	check(near.walk.size() == buildings, "%s: every building has walkable floors (%d of %d)" % [label, near.walk.size(), buildings])
	check(near.solid.size() >= buildings, "%s: every building has solid walls (%d solids for %d buildings)" % [label, near.solid.size(), buildings])
	check(near.occluders.size() == buildings, "%s: every building has an occluder" % label)
	for s: Dictionary in near.solid:
		check(s.shape != null and is_finite((s.xf as Transform3D).origin.x), "%s: solid shapes are valid" % label)
		break


# The ground has to be the same height on both sides of the line between two chunks.
func _check_seams(builder: ChunkBuilder, plan: WorldPlan) -> void:
	var n := ChunkBuilder.CELLS + 1
	var worst := 0.0
	for p: Vector2 in [Vector2(-70, 0), Vector2(330, -20), Vector2(-500, 100), Vector2(400, -410)]:
		var c := WorldPlan.chunk_of(p)
		var a := builder.build(c, ChunkBuilder.PART_NEAR).heightmap as PackedFloat32Array
		var east := builder.build(c + Vector2i(1, 0), ChunkBuilder.PART_NEAR).heightmap as PackedFloat32Array
		var south := builder.build(c + Vector2i(0, 1), ChunkBuilder.PART_NEAR).heightmap as PackedFloat32Array
		for k in n:
			worst = maxf(worst, absf(a[k * n + (n - 1)] - east[k * n]))
			worst = maxf(worst, absf(a[(n - 1) * n + k] - south[k]))
	check(worst < 0.001, "the ground matches across chunk borders (worst step %.4f m)" % worst)
