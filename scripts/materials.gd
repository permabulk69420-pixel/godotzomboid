# The game's material library: the tiling Poly Haven materials in assets/materials (albedo, normal, packed AO/roughness/metal),
# tiled at their real-world size, plus a few plain painted ones. Everything is multiplied by the mesh's vertex colours, which is
# where the baked shading lives (see tools/make_houses.py). One material per (kind, tint), shared by everything that uses it, since
# fewer materials means fewer draw calls on the Quest.
#
# All meshes that use these have UVs in metres (1 UV unit = 1 m along the surface), so a material's tile size alone sets its scale.
class_name Materials
extends RefCounted

const ROOT := "res://assets/materials/"
const TINT_SHADER := "res://shaders/tinted.gdshader"
const TILE_OVERRIDE := {"siding": 2.6, "lawn": 3.5, "gravel": 3.0, "dirt": 3.5, "forest_floor": 4.0, "dry_grass": 3.0, "sand": 3.0}   # siding: ~12 cm boards; lawn: larger so the repeat is less obvious

static var _info: Dictionary = {}
static var _cache: Dictionary = {}


static func _load_info() -> void:
	if not _info.is_empty():
		return
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "materials.json"))
	if parsed is Dictionary:
		_info = parsed
	else:
		push_error("Materials: could not read materials.json")


# The average colour of a material's albedo as linear light (what it looks like from far away).
static func average_linear(kind: String) -> Color:
	_load_info()
	if _info.has(kind) and _info[kind].has("avg"):
		var a: Array = _info[kind]["avg"]
		return Color(a[0], a[1], a[2]).srgb_to_linear()
	return Color(0.5, 0.5, 0.5).srgb_to_linear()


static func has_texture(kind: String) -> bool:
	_load_info()
	return _info.has(kind)


# A textured material, tinted (white = the photo's own colour).
static func textured(kind: String, tint: Color = Color.WHITE) -> StandardMaterial3D:
	var key := "%s/%s" % [kind, tint.to_html()]
	if _cache.has(key):
		return _cache[key]
	_load_info()
	var m := StandardMaterial3D.new()
	m.resource_name = key
	m.vertex_color_use_as_albedo = true
	m.albedo_color = tint
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	if _info.has(kind):
		var size: Array = _info[kind]["size_m"]
		var tile_x: float = TILE_OVERRIDE.get(kind, float(size[0]))
		var tile_y: float = TILE_OVERRIDE.get(kind, float(size[1]))
		m.uv1_scale = Vector3(1.0 / tile_x, 1.0 / tile_y, 1.0)
		m.albedo_texture = load(ROOT + kind + "/albedo.jpg")
		m.normal_enabled = true
		m.normal_texture = load(ROOT + kind + "/normal.jpg")
		m.roughness_texture = load(ROOT + kind + "/orm.jpg")
		m.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_GREEN
		m.roughness = 1.0
	else:
		push_warning("Materials: no textures for '%s'" % kind)
	_cache[key] = m
	return m


static var _tint_shaders: Dictionary = {}


static func _tint_shader(double_sided: bool) -> Shader:
	if _tint_shaders.has(double_sided):
		return _tint_shaders[double_sided]
	var base: Shader = load(TINT_SHADER)
	var shader := base
	if double_sided:
		shader = Shader.new()
		shader.code = base.code.replace("render_mode cull_back;", "render_mode cull_disabled;")
	_tint_shaders[double_sided] = shader
	return shader


# The world's surface material: a Poly Haven material (albedo + normal + packed AO/roughness/metal, tiled at its real size) that is
# tinted per vertex from the shared paint palette (TintPalette) and multiplied by the vertex colours (baked shading). One material
# per kind, shared by everything, however many differently painted houses use it.
static func tinted(kind: String, double_sided: bool = false) -> ShaderMaterial:
	var key := "tinted/%s/%s" % [kind, double_sided]
	if _cache.has(key):
		return _cache[key]
	_load_info()
	var m := ShaderMaterial.new()
	m.resource_name = key
	m.shader = _tint_shader(double_sided)
	m.set_shader_parameter("palette", TintPalette.texture())
	if _info.has(kind):
		var size: Array = _info[kind]["size_m"]
		var tile_x: float = TILE_OVERRIDE.get(kind, float(size[0]))
		var tile_y: float = TILE_OVERRIDE.get(kind, float(size[1]))
		m.set_shader_parameter("uv_scale", Vector2(1.0 / tile_x, 1.0 / tile_y))
		m.set_shader_parameter("albedo_tex", load(ROOT + kind + "/albedo.jpg"))
		m.set_shader_parameter("normal_tex", load(ROOT + kind + "/normal.jpg"))
		m.set_shader_parameter("orm_tex", load(ROOT + kind + "/orm.jpg"))
		m.set_shader_parameter("textured", true)
	else:
		push_warning("Materials: no textures for '%s'" % kind)
		m.set_shader_parameter("textured", false)
	_cache[key] = m
	return m


# An untextured painted surface (trim, doors, metal, furniture): palette tint x vertex colour.
static func painted(roughness: float = 0.7, double_sided: bool = false) -> ShaderMaterial:
	var key := "painted/%.2f/%s" % [roughness, double_sided]
	if _cache.has(key):
		return _cache[key]
	var m := ShaderMaterial.new()
	m.resource_name = key
	m.shader = _tint_shader(double_sided)
	m.set_shader_parameter("palette", TintPalette.texture())
	m.set_shader_parameter("textured", false)
	m.set_shader_parameter("plain_roughness", roughness)
	_cache[key] = m
	return m


# The far-away stand-in trees: plain colour, no specular glint (a low sun made them glare like snow).
static func far_tree() -> ShaderMaterial:
	if _cache.has("far_tree"):
		return _cache["far_tree"]
	var m := ShaderMaterial.new()
	m.resource_name = "far_tree"
	m.shader = _tint_shader(false)
	m.set_shader_parameter("palette", TintPalette.texture())
	m.set_shader_parameter("textured", false)
	m.set_shader_parameter("plain_roughness", 1.0)
	m.set_shader_parameter("specular_amount", 0.0)
	_cache["far_tree"] = m
	return m


# The terrain: lawn blended with forest floor by vertex alpha (see shaders/ground.gdshader). Meshes that are not terrain have alpha 1: lawn.
static func ground() -> ShaderMaterial:
	if _cache.has("ground"):
		return _cache["ground"]
	_load_info()
	var m := ShaderMaterial.new()
	m.resource_name = "ground"
	m.shader = load("res://shaders/ground.gdshader")
	m.set_shader_parameter("palette", TintPalette.texture())
	for pair in [["lawn", ""], ["forest_floor", "_b"]]:
		var kind: String = pair[0]
		var suffix: String = pair[1]
		var size: Array = _info[kind]["size_m"]
		var tile_x: float = TILE_OVERRIDE.get(kind, float(size[0]))
		var tile_y: float = TILE_OVERRIDE.get(kind, float(size[1]))
		m.set_shader_parameter("uv_scale" + suffix, Vector2(1.0 / tile_x, 1.0 / tile_y))
		m.set_shader_parameter("albedo_tex" + suffix, load(ROOT + kind + "/albedo.jpg"))
		m.set_shader_parameter("normal_tex" + suffix, load(ROOT + kind + "/normal.jpg"))
		if suffix == "":
			m.set_shader_parameter("orm_tex", load(ROOT + kind + "/orm.jpg"))
	_cache["ground"] = m
	return m


# The material for a ground / architecture batch key (see RoadNet.BATCH and the chunk builder).
static func for_batch(key: String) -> Material:
	match key:
		"lawn":
			return ground()
		"asphalt", "footpath", "driveway", "gravel", "dirt", "paving", "dry_grass", "forest_floor", "mud", "sand", "rock":
			return tinted(key)
		"asphalt_marked":
			return tinted("asphalt")
		"concrete":
			return tinted("footpath")
		"painted":
			return painted(0.6)
		"painted_rough", "far_ground", "far_arch":
			return painted(0.9)
		"far_tree":
			return far_tree()
		"glass":
			return glass()
		"water":
			return water()
		"ivy":
			return foliage_shaded("ivy", false)
		"foliage_tree":
			return foliage_shaded("leaf_cluster", true)
	if key.begins_with("tex:"):
		return tinted(key.substr(4))
	push_warning("Materials: no material for batch '%s'" % key)
	return painted()


# A plain painted or plastic surface: one colour, still shaded by the baked vertex colours.
static func plain(colour: Color, roughness: float = 0.7, double_sided: bool = false) -> StandardMaterial3D:
	var key := "plain/%s/%.2f/%s" % [colour.to_html(), roughness, double_sided]
	if _cache.has(key):
		return _cache[key]
	var m := StandardMaterial3D.new()
	m.resource_name = key
	m.vertex_color_use_as_albedo = true
	m.albedo_color = colour
	m.roughness = roughness
	if double_sided:
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
	_cache[key] = m
	return m


# Leaves: clumps on cards, cut out by the texture's alpha (alpha-to-coverage smooths the edges with MSAA), seen from both sides.
# `texture` is one of assets/foliage/*.png: leaf_cluster (trees, bushes), ivy, grass.
static func foliage(texture: String = "leaf_cluster") -> StandardMaterial3D:
	var key := "foliage/" + texture
	if _cache.has(key):
		return _cache[key]
	var m := StandardMaterial3D.new()
	m.resource_name = key
	m.albedo_texture = load("res://assets/foliage/%s.png" % texture)
	m.vertex_color_use_as_albedo = true
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	m.alpha_scissor_threshold = 0.5
	m.alpha_antialiasing_mode = BaseMaterial3D.ALPHA_ANTIALIASING_ALPHA_TO_COVERAGE
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.roughness = 0.85
	m.metallic_specular = 0.2
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	_cache[key] = m
	return m


# Leaf cards (and, for trees, the bark in the same mesh) with the foliage shader: `texture` is one of assets/foliage/*.png.
static func foliage_shaded(texture: String = "leaf_cluster", with_bark: bool = true) -> ShaderMaterial:
	var key := "foliage_shaded/%s/%s" % [texture, with_bark]
	if _cache.has(key):
		return _cache[key]
	var m := ShaderMaterial.new()
	m.resource_name = key
	m.shader = load("res://shaders/foliage.gdshader")
	m.set_shader_parameter("leaf_tex", load("res://assets/foliage/%s.png" % texture))
	if with_bark:
		m.set_shader_parameter("bark_tex", load(ROOT + "bark/albedo.jpg"))
	_cache[key] = m
	return m


# Calm water (see shaders/water.gdshader). The ripple texture is made once, from noise.
static func water() -> ShaderMaterial:
	if _cache.has("water"):
		return _cache["water"]
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = 0.045
	noise.fractal_octaves = 3
	noise.seed = 5
	var height := noise.get_seamless_image(128, 128)
	height.bump_map_to_normal_map(4.0)
	var m := ShaderMaterial.new()
	m.resource_name = "water"
	m.shader = load("res://shaders/water.gdshader")
	m.set_shader_parameter("ripple", ImageTexture.create_from_image(height))
	_cache["water"] = m
	return m


static func glass() -> StandardMaterial3D:
	if _cache.has("glass"):
		return _cache["glass"]
	var m := StandardMaterial3D.new()
	m.resource_name = "glass"
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(0.10, 0.13, 0.15, 0.45)
	m.roughness = 0.05
	m.metallic_specular = 0.9
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	_cache["glass"] = m
	return m


# Everything the world will ever ask for, as small steps to run a few per frame while loading, so no texture is loaded or material built
# for the first time while you are walking about. (Returns Callables.)
static func preload_steps() -> Array:
	var steps: Array = []
	for kind in ["lawn", "asphalt", "footpath", "siding", "brick", "stucco", "shingles", "paving", "gravel", "dirt", "driveway", "plaster",
			"metal_wall", "metal_roof", "tile_roof", "concrete_wall", "factory_brick", "cladding", "concrete_floor", "checker_tiles", "shutter", "forest_floor", "dry_grass", "rock", "sand"]:
		if _info_has(kind):
			steps.append(func(): tinted(kind))
	steps.append(func(): ground())
	steps.append(func(): painted(0.9))
	steps.append(func(): painted(0.6))
	steps.append(func(): glass())
	steps.append(func(): water())
	steps.append(func(): foliage_shaded("leaf_cluster", true))
	steps.append(func(): foliage_shaded("grass", false))
	steps.append(func(): foliage_shaded("ivy", false))
	# the interior surfaces of houses, in every colour a house can be given
	for surface in ["ceiling", "floor_wood", "floor_tiles", "floor_concrete", "floor_checker", "metal", "porch", "furn_wood", "appliance", "counter"]:
		steps.append(func(): for_house_surface(surface, {}))
	for c in Styles.INSIDE:
		steps.append(func(): for_house_surface("int_wall", {"inside": c}))
	for c in Styles.FABRIC:
		steps.append(func(): for_house_surface("fabric", {"fabric": c}))
	for c in Styles.DOOR:
		steps.append(func(): for_house_surface("door", {"door": c}))
	return steps


static func _info_has(kind: String) -> bool:
	_load_info()
	return _info.has(kind)


# The material for one surface of a house, by the name it was given in Blender, for a house dressed in `style`
# ({wall, wall_tint, roof_tint, trim, inside}).
static func for_house_surface(surface: String, style: Dictionary) -> Material:
	match surface:
		"ext_wall":
			return textured(style.wall, style.wall_tint)
		"roof":
			return textured("shingles", style.roof_tint)
		"trim":
			return plain(style.trim, 0.6)
		"glass":
			return glass()
		"int_wall":
			return textured("plaster", style.inside)
		"ceiling":
			return textured("plaster", Color(0.95, 0.95, 0.93))
		"floor_wood":
			return textured("wood_floor")
		"floor_tiles":
			return textured("tiles")
		"floor_concrete":
			return textured("concrete_floor")
		"floor_checker":
			return textured("checker_tiles")
		"metal":
			return plain(Color(0.42, 0.44, 0.47), 0.5)
		"stair", "sign", "awning", "wall_base":
			return plain(Color(0.55, 0.5, 0.45), 0.8)
		"porch":
			return textured("footpath")
		"garage_door":
			return plain(style.trim.darkened(0.05), 0.5)
		"door":
			return plain(style.door, 0.5, true)
		"fabric":
			return plain(style.fabric, 0.95)
		"furn_wood":
			return textured("wood_floor", Color(0.62, 0.48, 0.38))
		"appliance":
			return plain(Color(0.88, 0.88, 0.86), 0.3)
		"counter":
			return plain(Color(0.55, 0.53, 0.50), 0.4)
	push_warning("Materials: unknown house surface '%s'" % surface)
	return plain(Color.MAGENTA)
