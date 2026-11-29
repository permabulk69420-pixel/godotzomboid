# The shared table of paint colours. A mesh vertex carries an index into this table in UV2.x (see shaders/tinted.gdshader), so houses,
# fences, signs and so on can each have their own colours while sharing one material, and a whole chunk's worth of them can be one mesh.
# Colours are registered while the world is planned (single-threaded); workers only ever read the indices.
class_name TintPalette
extends RefCounted

const SIZE := 256

static var _colours: Array[Color] = [Color.WHITE]      # entry 0 is "no tint"
static var _lookup: Dictionary = {}
static var _image: Image
static var _texture: ImageTexture
static var _uploaded := 0
static var _frozen := false


# The palette index of a colour (registered on first use). Colours are matched at 8 bits per channel.
static func index_of(c: Color) -> int:
	var key := c.to_html(false)
	if _lookup.has(key):
		return _lookup[key]
	if _frozen:
		push_warning("TintPalette is frozen; colour %s was not registered, using white" % key)
		return 0
	if _colours.size() >= SIZE:
		push_warning("TintPalette is full; using white for %s" % key)
		return 0
	_colours.append(Color.from_string(key, Color.WHITE))
	_lookup[key] = _colours.size() - 1
	return _colours.size() - 1


# After this, index_of only looks colours up (so worker threads can call it safely).
static func freeze() -> void:
	_frozen = true


static func colour_at(index: int) -> Color:
	return _colours[index]


static func count() -> int:
	return _colours.size()


# The palette as a texture for the shader. Call again after registering more colours; the same texture object is updated.
static func texture() -> ImageTexture:
	if _image == null:
		_image = Image.create(SIZE, 1, false, Image.FORMAT_RGBA8)
		_image.fill(Color.WHITE)
	if _uploaded != _colours.size() or _texture == null:
		for i in _colours.size():
			_image.set_pixel(i, 0, _colours[i])
		if _texture == null:
			_texture = ImageTexture.create_from_image(_image)
		else:
			_texture.update(_image)
		_uploaded = _colours.size()
	return _texture
