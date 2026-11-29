# How a building is dressed: wall material and colours, roof, trim, door. Colours are registered in the shared palette, so a style
# is a handful of small integers (palette indices) plus the plain Colors the interior materials still use.
class_name Styles
extends RefCounted

const SIDING := [Color(0.95, 0.94, 0.90), Color(0.93, 0.88, 0.72), Color(0.74, 0.80, 0.84), Color(0.72, 0.78, 0.68),
	Color(0.82, 0.76, 0.66), Color(0.70, 0.71, 0.72), Color(0.88, 0.80, 0.78)]
const STUCCO := [Color(0.96, 0.92, 0.82), Color(0.92, 0.85, 0.74), Color(0.95, 0.88, 0.84)]
const ROOF := [Color(1, 1, 1), Color(0.72, 0.72, 0.74), Color(0.85, 0.74, 0.64), Color(0.55, 0.55, 0.58)]
const TRIM := [Color(0.93, 0.93, 0.90), Color(0.93, 0.93, 0.90), Color(0.30, 0.30, 0.32), Color(0.85, 0.82, 0.74)]
const DOOR := [Color(0.45, 0.10, 0.08), Color(0.12, 0.18, 0.30), Color(0.15, 0.25, 0.18), Color(0.35, 0.22, 0.12), Color(0.9, 0.9, 0.88)]
const FABRIC := [Color(0.30, 0.34, 0.42), Color(0.45, 0.38, 0.30), Color(0.35, 0.40, 0.32), Color(0.50, 0.30, 0.28)]
const BRICK := [Color(1, 1, 1), Color(0.95, 0.90, 0.88), Color(0.86, 0.82, 0.80)]
const CONCRETE := [Color(1, 1, 1), Color(0.92, 0.92, 0.88), Color(0.82, 0.84, 0.86)]
const METAL := [Color(0.64, 0.68, 0.70), Color(0.52, 0.60, 0.56), Color(0.48, 0.56, 0.66), Color(0.66, 0.52, 0.42), Color(0.80, 0.82, 0.82)]
const METAL_ROOF := [Color(1, 1, 1), Color(0.85, 0.88, 0.9), Color(0.78, 0.72, 0.68)]
const TILE_ROOF := [Color(1, 1, 1), Color(0.9, 0.85, 0.8)]
const ACCENT := [Color(0.62, 0.12, 0.10), Color(0.12, 0.28, 0.45), Color(0.15, 0.38, 0.22), Color(0.80, 0.62, 0.18), Color(0.35, 0.18, 0.40), Color(0.85, 0.85, 0.82)]
const BARN := [Color(0.55, 0.14, 0.10), Color(0.62, 0.17, 0.11), Color(0.50, 0.20, 0.13), Color(0.85, 0.83, 0.78)]
const LOG := [Color(0.52, 0.36, 0.22), Color(0.44, 0.30, 0.18), Color(0.60, 0.44, 0.28)]
const INSIDE := [Color(0.95, 0.94, 0.90), Color(0.92, 0.90, 0.82), Color(0.86, 0.88, 0.86), Color(0.94, 0.90, 0.86)]


static func pick(rng: RandomNumberGenerator, list: Array) -> Color:
	return list[rng.randi_range(0, list.size() - 1)]


# The paint colour a wall of this texture kind may be given.
static func tint_for(rng: RandomNumberGenerator, kind: String) -> Color:
	match kind:
		"siding":
			return pick(rng, SIDING)
		"stucco", "plaster":
			return pick(rng, STUCCO)
		"brick", "factory_brick":
			return pick(rng, BRICK)
		"metal_wall":
			return pick(rng, METAL)
		"concrete_wall", "cladding":
			return pick(rng, CONCRETE)
	return Color.WHITE


# A paint colour from a named list (a catalogue entry's "tint": barn red, log brown ...); white if the name is unknown.
static func named_tint(rng: RandomNumberGenerator, name: String) -> Color:
	match name:
		"barn":
			return pick(rng, BARN)
		"log":
			return pick(rng, LOG)
	return Color.WHITE


# A dressed-building style for the given wall kind ("siding", "brick", "stucco", or any texture kind from the materials list).
static func house(rng: RandomNumberGenerator, wall_kind: String, wall_tint: Color = Color.WHITE, roof_kind: String = "shingles") -> Dictionary:
	var roof_list: Array = ROOF
	if roof_kind == "metal_roof":
		roof_list = METAL_ROOF
	elif roof_kind == "tile_roof":
		roof_list = TILE_ROOF
	var s := {"wall": wall_kind, "wall_tint": wall_tint, "roof_kind": roof_kind, "roof_tint": pick(rng, roof_list), "trim": pick(rng, TRIM),
		"door": pick(rng, DOOR), "fabric": pick(rng, FABRIC), "inside": pick(rng, INSIDE), "accent": pick(rng, ACCENT)}
	return finish(s)


# Register the style's colours in the palette (the indices the merged meshes carry).
static func finish(s: Dictionary) -> Dictionary:
	s["i_wall"] = TintPalette.index_of(s.wall_tint)
	s["i_roof"] = TintPalette.index_of(s.roof_tint)
	s["i_trim"] = TintPalette.index_of(s.trim)
	s["i_door"] = TintPalette.index_of(s.door)
	s["i_garage"] = TintPalette.index_of((s.trim as Color).darkened(0.05))
	s["i_accent"] = TintPalette.index_of(s.accent)
	# the far-away versions are plain colours: the texture's average colour times the paint, as the shader would have mixed them
	s["i_wall_far"] = TintPalette.index_of(far_colour(String(s.wall), s.wall_tint))
	s["i_roof_far"] = TintPalette.index_of(far_colour(String(s.roof_kind), s.roof_tint))
	return s


# What a textured, tinted surface looks like from far away, as an sRGB colour for the palette.
static func far_colour(texture_kind: String, tint: Color) -> Color:
	var lin := Materials.average_linear(texture_kind) * tint.srgb_to_linear()
	return Color(lin.r, lin.g, lin.b).linear_to_srgb()
