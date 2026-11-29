# Godot Zomboid — notes for Claude

## What this is
A Project Zomboid–style survival game for **Meta Quest 3**, played in VR first person, made in **Godot 4.7** (GL Compatibility
renderer). Setting: a town some years after an outbreak, overgrown (I Am Legend feel). Quiet, beautiful days; frightening
nights. Every building should be enterable wherever practical.

Kane cares a lot about it **looking beautiful on the Quest 3**. Beauty comes from art direction, lighting, fog, colour and
consistency, not raw polygon counts. A locked frame rate counts as part of looking good.

The world so far is **environment only** (terrain, roads, buildings, vegetation, props). No NPCs, zombies, vehicles, combat,
inventory or survival systems exist yet; add them on top of this world, don't redesign it.

**Kane wants the world to be generic: a base he can reuse for any open-world game.** So `scripts/world/` (with `scripts/materials.gd`, `shaders/`
and `assets/`) knows nothing about survival or zombies, and everything a game needs to put things in the world is a question it can ask or a
signal it can listen to: see "Building a game on this world" below. Keep it that way: game rules go on top, never into the world code.

## How we work
- Kane has **no PC**. Pipeline: Claude writes code and assets → push to `main` → GitHub Actions builds the APK
  (`.github/workflows/build-quest.yml`) → it is published on the `quest-latest` release → Kane installs it and reports back.
  Batch several changes per build and tell Kane exactly what to look at in each one. Never claim Quest performance is verified:
  every number below was measured in Claude's software-rendered workspace, not on the headset.
- Claude's workspace has no GPU, so Godot's own lightmap baker can't be used. Instead the Blender scripts (`pip install bpy`, Cycles on
  CPU) bake shading into **vertex colours** (near AO x sky visibility), which every material multiplies in. Surfaces are gridded
  (~0.35 m) so the shading has vertices to live on (big plain buildings use a coarser grid, see `cell_scale`). Check results by rendering
  previews in Blender (`--preview` writes /tmp/*.png) and reading the images.
- **Claude can run Godot in its own workspace.** Install: download
  `https://github.com/godotengine/godot-builds/releases/download/4.7.2-stable/Godot_v4.7.2-stable_linux.x86_64.zip`, unzip to
  `/usr/local/bin/godot`, then `godot --headless --import`. Run the tests before pushing. Run the game and take screenshots with
  software OpenGL (Mesa + Xvfb are installed):
  `xvfb-run -a -s "-screen 0 1280x720x24" godot --rendering-driver opengl3 -s res://tools/screenshots.gd -- --only=name,name --size=960x540 --msaa=0`
  → `shots/*.png` (gitignored; viewpoints are listed in `_plan_shots()`, add one to look at something new). Look at the pictures before
  saying something looks right. Software rendering is slow (minutes per batch): use small sizes and `--msaa=0`.
- Tools (all run from the project folder): `tools/plan_map.gd` (headless; top-down map of the plan → `shots/plan_map.png`, `--crop` and
  `--scale`), `tools/measure_world.gd` (draw calls, triangles, memory and main-thread step times from ~70 viewpoints, plus what the worst
  ones are made of; takes 20-40 minutes), `tools/road_lab.gd` (junction experiments).
- If something can't be done, stop and tell Kane. Don't quietly switch to a different approach.
- Scenes are built in code (like Kane's other Quest projects); `scenes/main.tscn` only holds `scripts/main.gd`.
- Logic tests live in `tests/*.gd` and run in CI before the export (`godot --headless -s res://tests/<name>.gd`, exit code 1 on failure;
  CI also runs the main scene headless for 300 frames and fails on any SCRIPT ERROR). `world_plan` (reproducibility, roads connected and
  clear of each other, buildings inside their lots and level, props), `world_chunks` (builds a chunk of every kind of place, far and near;
  geometry budgets, collision, reproducibility, no seams in the ground), `world_stream` (runs the streaming world, jumps around the map,
  rays down and sideways must hit ground, floors and walls), `building_walk` (a body like the player's walks into every kind of building through
  its front door, up its stairs to the top storey, and over its floors: no sealed rooms, no furniture across a doorway), `model_faces` (no prop
  model is inside out), `warp` (the places list, the menu, and warping puts you down on built ground, looking the right way), `sky_cycle` (every
  hour of the day is a sane, smoothly changing sky and the golden hour is the original look), `hands`. `world_plan` also covers the ponds, the
  queries a game asks and the hand-edit layer; `world_stream` wades into the lake and two ponds and checks the chunk signals. They take about 7
  minutes together.
- Keep notes and scratch files out of the repo. No README files.

## The world
**1280 x 1280 m (+-640), seed-generated, streamed in 64 m chunks.** Everything is built from a seed: `WorldPlan.generate(seed)` makes plain
data (terrain, roads, lots, props); `ChunkBuilder.build(chunk, part)` turns the plan into one chunk's meshes and shapes; `World` streams
chunks around the player. Hand edits live in a separate layer on top of the generated data (`assets/world/overrides.json`, optional: props to
add or remove, extra named places; see `scripts/world/overrides.gd`), so regenerating never loses them.

Code (`scripts/world/`):
- `geo`, `road_profiles`, `road_net` — curved roads from profiles (centre line + six-point cross-section: carriageway, kerb, verge, footpath),
  junction polygons with fillets, cul-de-sac turning circles, bridge clearance. A junction is one **plane** fitted to the roads that meet
  there; roads lie in it near the junction. Node/road graph with `split_road`, `node_at_or_split`.
- `terrain` — analytic `height(x, z)`: base (blobs, tilt, noise) → lot pads → road stamps (the nearest only) → creek channel last. Lakes and ponds
  are blobs of negative height (a pond is three overlapping dips, so its shore is not a circle) with a water level just under the lowest point of the
  rim; `plan.waters` lists them all (`water_at`, `is_underwater`), the water is a flat disc per chunk that the land hides at the shore, and where the
  water is deeper than about 40 cm an invisible solid-layer wall stops the player's body (wading to the knees). Spatial grid
  of stamps. The ground under roads is cut level with the surface (BED 0.1 m below), under junctions it follows the plane exactly.
- `occ_grid` — 2 m occupancy (road, building, lot, water, paved, clear) used while planning and while placing trees and props.
- `districts` — the hand-authored layout: macro terrain (ridge, church hill, lake basin, east rise), lake and Mill Creek, arterials, the old
  suburb grid with alleys, collectors, cul-de-sacs (checked for room), downtown Main Street, apartments, the strip, industry, farm lanes,
  park promenade, two dirt trails, and the **zones** (building types, lot sizes, setbacks, yard kind per kind of place) plus **landmarks**
  (school, petrol station placed first; the church at the end of Hill Road). `COVER_RECTS` says what grows where (woods, conifers, meadow).
- `lot_placer` — walks along a road (or round a cul-de-sac) placing lots: picks a building, a lot as wide as it needs, sets it back,
  checks it fits (clear of roads, other lots, water, steep ground; footprint inside its own quad), claims the ground. `level_buildings`
  gives every building a foundation pad last.
- `prop_placer` — everything small by rule (hydrants, stop signs and traffic lights, utility poles with wires, mailboxes, benches, dumpsters,
  works-yard clutter, school playground, graveyard, silos, docks, water towers, park furniture) into `plan.props`/`plan.wires`.
- `chunk_builder` — merges everything of one chunk per material (one mesh = one draw call). **Far part** (every chunk to 300 m): plain-coloured
  ground+roads+water, building LOD hulls, tree stand-ins (one MultiMesh, cone or ball by majority), landmarks. **Near part** (to 108 m):
  textured ground, merged building exteriors, interiors (own nodes, visible within 32 m), woods merged into one foliage mesh, props, wires,
  road markings, parking bays, collision (heightmap + road trimesh + merged solids), occluders. Built on worker threads from plain data;
  the main thread only creates nodes, a few ms per frame (`World` attach steps).
- `places` — `plan.places`: where to arrive at each district, landmark building, water and feature (a standing spot found by search: dry, clear of
  buildings and props), with the way to look. `stand_near(plan, p)` finds a spot for anything else.
- `world` — streaming, tiers, attach budget, warm-up of every material before play, edge walls, `is_area_loaded` / `is_ground_ready`, and the signals
  `ready_to_play`, `chunk_ready(c)`, `chunk_freed(c)`.
- `building_catalog`, `building_kit`, `tree_kit`, `prop_kit`, `veg_kit` — read the Blender models into plain arrays (main thread, at start-up).
- `styles`, `palette`, `mesh_batch` — paint colours (a 256-entry palette; a vertex carries an index in UV2.x), the batch everything merges into.

Shaders: `tinted` (every textured/painted surface: palette tint x vertex colour, tangent-free normal mapping), `ground` (lawn blended into
forest floor by vertex alpha: woods, slopes, shores), `foliage` (alpha scissor + alpha-to-coverage), `water` (opaque, rippled normals).

### Buildings (Blender, enterable, one GLB each)
- `tools/make_houses.py`: 8 single-storey ranch variants (the kit: walls, roofs, windows, baking). `tools/bkit.py` is the room-based engine on top
  of it (rooms, partitions with doorways, windows by rule, stairs, roofs, furniture blocks, collision, occluders, LOD hull);
  `tools/make_buildings.py` holds the blueprints: two-storey house, bungalows (hip, front gable), apartments (3-4 storeys), shops with flats,
  diner, strip malls, supermarket, warehouses (roll-up doors), church (tower and spire), schools (gym), barns, cabins, petrol station with canopy.
  Run `python3 tools/make_buildings.py [--only key,key] [--preview]`; it writes `assets/buildings/<key>.glb` and `buildings.json` (footprint, door,
  walls and roof textures, optional paint list `tint`). To add a building: write a blueprint, run it, put its key in a zone in `districts.gd`.
- Each GLB has exterior, interior, glass, lod, collision_solid (layer 1), collision_walk (layer 2). Windows count as solid; doorways are open.
- Props: `tools/make_props.py` → `assets/props/props.glb` + `props.json` (37 small models built from boxes and prisms, painted by name:
  `p_wood`, `p_metal`... and `p_main` chosen per instance). To add one: a function in make_props.py, a rule in `prop_placer.gd`.
- Trees: `tools/make_trees.py` grows trees in Blender (street trees, oak, birch, pines, spruce, dead tree, bushes, ferns; bark tubes + leaf-clump
  cards with crown-shaped normals, 100-3000 tris) into `assets/trees/`. Woods are merged static geometry per chunk, street/yard trees MultiMeshes.

### Materials
`tools/fetch_materials.py` downloads CC0 Poly Haven materials (albedo, normal, packed AO/rough/metal) into `assets/materials/<name>/` with real-world
sizes and average colours in `materials.json`. All meshes use **UVs in metres**, so a material's tile size alone sets its scale. `scripts/materials.gd`
builds the shared materials; `preload_steps()` creates all of them and the world draws each once before play (no shader hitches in play).

## Building a game on this world (the hooks)
Everything is plain data or a signal; nothing here knows about any game. `World` is a node (`World.new(seed)`, set `focus` to the node it should stream
round, usually the camera); `world.plan` is a `WorldPlan`, the same for the same seed.
- **When to start**: `ready_to_play` (the ground round the player is built). After moving the player a long way, wait for `is_ground_ready(pos)`.
- **Streaming hooks**: `chunk_ready(c)` fires when a 64 m chunk has collision, rooms and props (fill it with your own things: use the queries below and
  your own seeded rng, so it fills the same way every time); `chunk_freed(c)` when it goes (take your things back). `WorldPlan.chunk_of(Vector2)`.
- **Questions** (all on the plan): `terrain.height(x, z)`, `surface_at(x, z)` ("water", "building", "road", "paved", "yard", "woods", "meadow", "open"),
  `district_at(x, z)`, `is_underwater(x, z, y)`, `water_at`, `buildings()` (each with its door, the way out of it, floor height, storeys, type, district)
  and `building_at(p)`, `spawn_point(rng, rect, surfaces)` for a free spot on open ground, `places` / `place_by_id` / `nearest_place`, the road graph
  `net` (`nearest_road_point`), `occ` (2 m flags), `ChunkBuilder.wild_props_in(rect)` for the natural rocks, logs and stumps.
- **Physics**: solid things are on layer 1 (`World.SOLID_LAYER`), things to stand on on layer 2 (`World.WALK_LAYER`); a floor inside a building is in
  the group `house_floor`. The player here follows the walk layer with a ray and slides along the solid layer (see `scripts/main.gd`).
- **Fast travel**: `Warp` (scripts/warp.gd) lists `plan.places`, fades, puts the player down on safe ground facing the place and waits for the ground:
  `warp.warp_to("downtown")`, signals `moved` and `arrived`. Y on the left controller (T on a keyboard) opens its menu.
- **Dressing the world without code**: `assets/world/overrides.json` adds or removes props and adds places (format in `scripts/world/overrides.gd`).
- **Time of day**: `SkyCycle` (scripts/sky_cycle.gd) lights the same scene for any hour; `main.set_hour(h)`; X on the left controller (N on a keyboard) steps
  through sunrise, morning, noon, golden hour (the default), dusk and night. It changes only light colours and the sun's direction, so it costs nothing.
- **Changing the world**: the layout is authored in `scripts/world/districts.gd` (roads, zones, `DISTRICTS`, `PONDS`, landmarks); new buildings are
  blueprints in `tools/make_buildings.py`; new props are functions in `tools/make_props.py` plus a rule in `prop_placer.gd`; a different `seed`
  changes the lots, props, trees and details but not the authored layout.

## Performance (measured in the workspace's software renderer: counts are real, frame times are not)
Budget Kane gave: roughly 1.3-1.8 M triangles on screen, ~400 draw calls. Measured over 67 viewpoints spread over every road (including alleys,
the densest places): camera pass **draw calls median 142, p95 191, max 213**; **triangles median 211k, p95 408k, max 423k** (with shadow passes max
710k); texture memory 126 MB, video 179 MB. A second run over 13 chosen places with the final code (downtown Main Street, the strip, industry,
the school, church hill, a farm; `--only-views --view=name:x,z,dx,dz`) gave at most 177 calls and 339k triangles. A third run over the ponds, the
lake shore, the start street and two busy places gave at most 250 calls (the start street looking east along Maple Street) and 578k triangles (a
view in dense woods; 1.06 M with the shadow passes): dense woods are the heaviest places in triangles, and their foliage overdraw is the thing most
likely to cost on the headset. The headset has not been tested with this world.
- Draw calls are the constraint: merge per chunk per material, one palette shader, far/near split (two draws per far chunk: land+roads+hulls as one mesh, the trees as one MultiMesh), interiors only within
  32 m, woods as one mesh per chunk, props/wires/markings/bays all in one "painted" mesh per chunk.
- MSAA 8x, occlusion culling, render scale and the lighting set-up are unchanged from before the world was built.
- Far chunks cost two draws each, so the number of far chunks in view (LOAD_RADIUS 300 m) is the biggest single part of a frame's draw calls.
- Main-thread work per frame while streaming is budgeted (`ATTACH_BUDGET_MS`); chunk parts are built on worker threads (`MAX_BUILDS` at once).

## Design decisions
- **Modular kits**, not unique whole houses: matching pieces with consistent scale, texel density and materials. Unique models only for landmarks.
- **Props by rules**; **streaming in chunks**; **shared materials**; **overgrowth is expensive** (alpha overdraw on Quest): mostly mesh foliage and
  vines, grass cards only near the player (near chunks only), no transparency elsewhere.
- Roads are data with profiles, so a new kind of road is one entry in `road_profiles.gd`. Lots follow curved roads and fan round cul-de-sacs.
- **Day/night**: real-time sun + baked AO only (the AO is time-independent), which is what `SkyCycle` does; the game still starts in the golden hour.
  Open: how dark the nights should be, and lit windows and street lamps at night (not built; a game can add its own lights).
- **Fog** fades to zero when the player stands on a house floor (group `house_floor`); it hazed interiors. The sky's ground colour matches the fog so
  the land fades into haze past the last far chunk. Invisible walls close the map edge.

## Pitfalls we hit (so we don't again)
- Packed arrays pulled out of a Dictionary/Array via `as` are **copies**: build with Arrays, or read-modify-write.
- `array * transform` is the INVERSE; use `transform * array`. Godot's normal of triangle (a, b, c) is (c - a) x (b - a).
- GDScript here treats Variant type inference as an error: write explicit types (`var x: float = d.y`, `for v: float in [...]`).
- Worker threads must not call RenderingServer functions that return values: load kits (GLB reads) on the main thread first. Any WorkerThreadPool
  task must be waited for (and `World._exit_tree` does) or quitting hangs.
- The terrain applies only the nearest road stamp: roads that come near each other (a turning circle next to an arterial) produce banks; the
  `world_plan` test checks road clearance.
- The occupancy grid is 2 m: start free-run probes >= 2.5 m out. LOD hulls must be baked separately from the exterior (coplanar = black AO).
- Specular on the plain far-tree material made backlit stand-ins glare white: `far_tree` has no specular.
- Paint/markings 3 cm over the asphalt: a smaller step z-fights at 100 m.
- A blueprint's `connect(level, a, b, at, ...)` cuts a doorway only where rooms `a` and `b` really share a wall at `at`; if they do not, it silently
  cuts nothing (a bedroom was sealed that way). Furniture of the ordinary rooms goes through `put(..., clear=True)`, which skips anything in a
  doorway's 0.85 m approach lane. Stairs arriving at a wall without a doorway on the landing, shelves behind a doorway, a flat reachable only
  through a missing door: run `tests/building_walk.gd` after changing a blueprint, and read its "biggest stretch" lines.

## Current state
- The world: old suburb grid with alleys, cul-de-sac suburb and estates on the north-west ridge, church hill with graveyard and water tower, downtown
  Main Street (shops, diner, traffic lights, zebra crossings), apartments, the strip (malls, supermarket, parking lots), industry (warehouses, works
  yards, containers), farms (barns, silos, bales, rail fences), the lake with cabins and docks, Mill Creek with bridges, the park (playground,
  furniture along the promenade), two dirt trails, a town hall and fire station downtown, a patchwork of crop fields (vertex colours), woods and meadows
  in between. About 205 buildings and 750 props. Deep lake water is an invisible wall for the player's body (wade to the knees); the map edge is walled.
- Player: left stick walks (click it in to sprint until the stick returns to centre), right turns; the body slides along solid things and its height
  follows the walkable layer (steps, porches). VR hands from Kane's Humansandbox repo (`scripts/vr_hands.gd`, `scripts/hand_model.gd`,
  `assets/hands/`): grip curls, trigger pinches, both make a fist. Not testable in flat screenshots; `tests/hands.gd` checks they load.
- Four ponds (park, farmland, west woods, hill) with benches and jetties, the lake and Mill Creek; 27 named places and a warp menu to go to them.
- Not done: road/terrain far beyond 300 m, loot, NPCs/zombies, vehicles, day/night (open question, see Design decisions), street name text,
  second storey for the bungalows.
