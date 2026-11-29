# A building model unpacked for the world: its exterior as plain packed arrays per surface (so a chunk can merge any number of buildings
# into a few meshes without touching the rendering server), the interior as a shared mesh, and ready-made collision shapes and occluder.
#
# Loading reads geometry back from the rendering server, so it must happen on the MAIN thread (preload() at start-up, a few per frame).
# Worker threads only ever read the finished kits.
class_name BuildingKit
extends RefCounted

static var _cache: Dictionary = {}
static var _mutex := Mutex.new()


static func is_loaded(key: String) -> bool:
	_mutex.lock()
	var ok := _cache.has(key)
	_mutex.unlock()
	return ok


# Read-only after loading, so workers may call this freely; the kit must already have been preloaded.
static func get_kit(key: String) -> Dictionary:
	_mutex.lock()
	var kit: Variant = _cache.get(key)
	_mutex.unlock()
	if kit == null:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			return preload_kit(key)
		push_error("BuildingKit: '%s' was not preloaded" % key)
		return {}
	return kit


static func preload_kit(key: String) -> Dictionary:
	if is_loaded(key):
		return get_kit(key)
	var kit := _load(key)
	_mutex.lock()
	_cache[key] = kit
	_mutex.unlock()
	return kit


static func _load(key: String) -> Dictionary:
	var entry := BuildingCatalog.get_entry(key)
	var kit := {"key": key, "entry": entry, "ext": {}, "glass": {}, "lod": {}, "interior": null, "interior_names": PackedStringArray(),
		"solid": null, "walk": null, "occluder": null, "ext_tris": 0, "interior_tris": 0}
	var scene: PackedScene = load(entry.file)
	if scene == null:
		push_error("BuildingKit: cannot load " + String(entry.file))
		return kit
	var root: Node = scene.instantiate()
	for child in root.find_children("*", "MeshInstance3D", true, false):
		var mi := child as MeshInstance3D
		var part := String(mi.name).to_lower()
		var xf := Transform3D()
		var up: Node = mi
		while up != root and up != null:
			xf = (up as Node3D).transform * xf
			up = up.get_parent()
		if part.begins_with("collision"):
			var shape := ConcavePolygonShape3D.new()
			shape.set_faces(xf * mi.mesh.get_faces())
			kit["walk" if part.contains("walk") else "solid"] = shape
		elif part == "lod":
			for i in mi.mesh.get_surface_count():
				var source := mi.mesh.surface_get_material(i)
				var surface_name := (source.resource_name if source != null else "").get_slice(".", 0)
				var packed := _pack(mi.mesh.surface_get_arrays(i), xf)
				if kit.lod.has(surface_name):
					_append(kit.lod[surface_name], packed)
				else:
					kit.lod[surface_name] = packed
		elif part.begins_with("exterior") or part == "glass":
			var target: Dictionary = kit["glass" if part == "glass" else "ext"]
			for i in mi.mesh.get_surface_count():
				var source := mi.mesh.surface_get_material(i)
				var surface_name := (source.resource_name if source != null else "").get_slice(".", 0)
				var packed := _pack(mi.mesh.surface_get_arrays(i), xf)
				if target.has(surface_name):
					_append(target[surface_name], packed)
				else:
					target[surface_name] = packed
				kit.ext_tris += packed.i.size() / 3
		elif part.begins_with("interior"):
			kit.interior = mi.mesh
			for i in mi.mesh.get_surface_count():
				var source := mi.mesh.surface_get_material(i)
				kit.interior_names.append((source.resource_name if source != null else "").get_slice(".", 0))
				kit.interior_tris += mi.mesh.surface_get_arrays(i)[Mesh.ARRAY_INDEX].size() / 3
	root.free()
	var flat: Array = entry.get("occluder", [])
	if not flat.is_empty():
		var verts := PackedVector3Array()
		var indices := PackedInt32Array()
		for i in range(0, flat.size(), 3):
			verts.append(Vector3(flat[i], flat[i + 1], flat[i + 2]))
			indices.append(i / 3)
		var occluder := ArrayOccluder3D.new()
		occluder.set_arrays(verts, indices)
		kit.occluder = occluder
	return kit


# A surface's arrays as the plain dictionary the batches merge: v, n, uv, c (vertex colours), i (indices).
static func _pack(arrays: Array, xf: Transform3D) -> Dictionary:
	var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var count := v.size()
	var n: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL] if arrays[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
	var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV] if arrays[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
	var c: PackedColorArray = arrays[Mesh.ARRAY_COLOR] if arrays[Mesh.ARRAY_COLOR] != null else PackedColorArray()
	var idx: PackedInt32Array
	if arrays[Mesh.ARRAY_INDEX] != null:
		idx = arrays[Mesh.ARRAY_INDEX]
	else:
		idx = PackedInt32Array()
		idx.resize(count)
		for k in count:
			idx[k] = k
	if n.size() != count:
		n.resize(count)
		n.fill(Vector3.UP)
	if uv.size() != count:
		uv.resize(count)
	if c.size() != count:
		c.resize(count)
		c.fill(Color.WHITE)
	if not xf.is_equal_approx(Transform3D()):
		v = xf * v
		n = Transform3D(xf.basis, Vector3.ZERO) * n
	return {"v": v, "n": n, "uv": uv, "c": c, "i": idx}


static func _append(into: Dictionary, more: Dictionary) -> void:
	var v: PackedVector3Array = into.v
	var base := v.size()
	v.append_array(more.v)
	into.v = v
	var n: PackedVector3Array = into.n
	n.append_array(more.n)
	into.n = n
	var uv: PackedVector2Array = into.uv
	uv.append_array(more.uv)
	into.uv = uv
	var c: PackedColorArray = into.c
	c.append_array(more.c)
	into.c = c
	var idx: PackedInt32Array = into.i
	for k in (more.i as PackedInt32Array).size():
		idx.append(more.i[k] + base)
	into.i = idx
