# The cross-section of every kind of road, as data. A road is built from its centre line outwards on both sides; each profile lists the
# points of one side as [offset from the centre line (m), height above the road surface (m), the surface of the band that ends there].
# A step up or down is two points at the same offset. EVERY profile has exactly six points in the same order, so that where two kinds of
# road meet, the bands round the corner can blend from one profile to the other:
#     0 road surface edge   1 kerb face (up)   2 kerb top   3 verge   4 footpath   5 footpath face (down to the lots)
# Bands of zero size (a road without a kerb, say) are simply skipped when the mesh is made.
# `half` is the half-width of the carriageway, `corridor` is where the lots begin.
class_name RoadProfiles
extends RefCounted

const PROFILES := {
	# the old street's own section: 8 m of road, a kerb, a grass verge, a footpath
	"local": {"half": 4.0, "corridor": 7.2, "fillet": 7.0, "lamp_gap": 26.0, "trees": true,
		"side": [[4.0, 0.0, "asphalt"], [4.0, 0.12, "kerb_face"], [4.15, 0.12, "kerb"], [5.2, 0.12, "verge"], [7.2, 0.12, "footpath"], [7.2, -0.3, "path_face"]]},
	# a collector: wider, with a centre line, trees in the verge
	"collector": {"half": 4.8, "corridor": 8.6, "fillet": 8.0, "lamp_gap": 30.0, "trees": true,
		"side": [[4.8, 0.0, "asphalt_marked"], [4.8, 0.14, "kerb_face"], [4.98, 0.14, "kerb"], [6.4, 0.14, "verge"], [8.6, 0.14, "footpath"], [8.6, -0.3, "path_face"]]},
	# an arterial: two lanes each way
	"arterial": {"half": 6.4, "corridor": 10.6, "fillet": 10.0, "lamp_gap": 34.0, "trees": true,
		"side": [[6.4, 0.0, "asphalt_marked"], [6.4, 0.14, "kerb_face"], [6.6, 0.14, "kerb"], [8.0, 0.14, "verge"], [10.6, 0.14, "footpath"], [10.6, -0.3, "path_face"]]},
	# the shopping street: parking lanes, then a wide paved footpath right up to the shop fronts
	"main": {"half": 6.0, "corridor": 11.0, "fillet": 9.0, "lamp_gap": 22.0, "trees": false,
		"side": [[6.0, 0.0, "asphalt_marked"], [6.0, 0.14, "kerb_face"], [6.2, 0.14, "kerb"], [6.2, 0.14, "verge"], [11.0, 0.14, "paving"], [11.0, -0.3, "path_face"]]},
	# industrial service road: no footpath, gravel shoulders
	"service": {"half": 4.2, "corridor": 6.6, "fillet": 9.0, "lamp_gap": 40.0, "trees": false,
		"side": [[4.2, 0.0, "asphalt"], [4.2, 0.04, "gravel"], [4.5, 0.04, "gravel"], [5.5, 0.04, "gravel"], [6.6, 0.04, "gravel"], [6.6, -0.3, "gravel"]]},
	# the lane behind a row of houses
	"alley": {"half": 2.3, "corridor": 3.1, "fillet": 4.5, "lamp_gap": 0.0, "trees": false,
		"side": [[2.3, 0.0, "asphalt"], [2.3, 0.03, "gravel"], [2.5, 0.03, "gravel"], [2.9, 0.03, "gravel"], [3.1, 0.03, "gravel"], [3.1, -0.3, "gravel"]]},
	# a country lane: gravel with grass edges
	"lane": {"half": 2.8, "corridor": 4.6, "fillet": 7.0, "lamp_gap": 0.0, "trees": false,
		"side": [[2.8, 0.0, "gravel"], [2.8, 0.0, "gravel"], [2.8, 0.0, "gravel"], [3.6, 0.0, "verge"], [4.6, 0.0, "verge"], [4.6, 0.0, "verge"]]},
	# a paved footpath through a park or between streets
	"path": {"half": 1.1, "corridor": 1.1, "fillet": 3.0, "lamp_gap": 0.0, "trees": false,
		"side": [[1.1, 0.0, "footpath"], [1.1, 0.0, "footpath"], [1.1, 0.0, "footpath"], [1.1, 0.0, "footpath"], [1.1, 0.0, "footpath"], [1.1, 0.0, "footpath"]]},
	# a dirt track
	"track": {"half": 0.9, "corridor": 1.5, "fillet": 3.0, "lamp_gap": 0.0, "trees": false,
		"side": [[0.9, 0.0, "dirt"], [0.9, 0.0, "dirt"], [0.9, 0.0, "dirt"], [1.2, 0.0, "verge"], [1.5, 0.0, "verge"], [1.5, 0.0, "verge"]]},
}


# How important a road is: traffic on a road of lower rank gives way at a junction (and equals give way to each other on small streets).
const RANK := {"arterial": 4, "main": 3, "collector": 3, "local": 2, "service": 2, "lane": 1, "alley": 0, "path": 0, "track": 0}


static func get_profile(kind: String) -> Dictionary:
	return PROFILES[kind]


static func half_of(kind: String) -> float:
	return PROFILES[kind].half


static func corridor_of(kind: String) -> float:
	return PROFILES[kind].corridor


# The six profile points of a kind, blended: t = 0 gives `a`, t = 1 gives `b`. Surfaces switch over halfway.
static func blend(a: String, b: String, t: float) -> Array:
	var pa: Array = PROFILES[a].side
	var pb: Array = PROFILES[b].side
	var out := []
	for i in 6:
		out.append([lerpf(pa[i][0], pb[i][0], t), lerpf(pa[i][1], pb[i][1], t), pa[i][2] if t < 0.5 else pb[i][2]])
	return out
