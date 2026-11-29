# A day in the sky: where the sun (and at night the moon) is, and the colours of the sky, the fog and the ambient light, for any hour of the day.
# The world is baked to look right in any light (ambient occlusion lives in the vertex colours; the sun and its shadows are real-time), so a time of
# day is only a matter of lighting the same scene differently. `HOUR_DEFAULT` is the golden hour the game has always started in; nothing changes
# until a game calls `apply`. One directional light does both jobs (it becomes the moon after dark), so the cost is the same at every hour.
class_name SkyCycle
extends RefCounted

const HOUR_DEFAULT := 17.5
const PRESETS := [[6.5, "Sunrise"], [10.0, "Morning"], [13.0, "Noon"], [17.5, "Golden hour"], [20.0, "Dusk"], [23.0, "Night"]]

# One row per key hour: light elevation and azimuth (degrees), light colour, light energy, sky top, sky horizon, ground at the horizon, ground
# below, fog colour, fog thickness (a multiple of the usual), ambient colour, ambient energy. Hours between keys are blended; 24 is 0 again.
const KEYS := [
	[0.0, 40.0, -150.0, Color(0.55, 0.66, 1.00), 0.22, Color(0.020, 0.030, 0.075), Color(0.050, 0.070, 0.130), Color(0.040, 0.050, 0.090), Color(0.020, 0.025, 0.040), Color(0.045, 0.055, 0.100), 1.3, Color(0.20, 0.24, 0.40), 0.55],
	[4.5, 36.0, -150.0, Color(0.55, 0.66, 1.00), 0.20, Color(0.030, 0.040, 0.100), Color(0.140, 0.160, 0.280), Color(0.080, 0.090, 0.150), Color(0.030, 0.035, 0.060), Color(0.100, 0.110, 0.190), 1.3, Color(0.24, 0.27, 0.42), 0.6],
	[5.75, 1.0, -266.0, Color(1.00, 0.55, 0.38), 0.35, Color(0.16, 0.22, 0.42), Color(0.88, 0.52, 0.40), Color(0.60, 0.45, 0.40), Color(0.30, 0.27, 0.26), Color(0.66, 0.50, 0.46), 1.1, Color(0.60, 0.56, 0.58), 0.7],
	[6.5, 7.0, -255.0, Color(1.00, 0.70, 0.50), 0.9, Color(0.24, 0.38, 0.64), Color(0.92, 0.70, 0.56), Color(0.74, 0.62, 0.52), Color(0.45, 0.40, 0.36), Color(0.84, 0.70, 0.60), 1.0, Color(0.72, 0.70, 0.68), 0.9],
	[9.0, 32.0, -222.0, Color(1.00, 0.92, 0.80), 1.2, Color(0.30, 0.50, 0.78), Color(0.82, 0.84, 0.86), Color(0.74, 0.74, 0.70), Color(0.50, 0.48, 0.44), Color(0.78, 0.80, 0.80), 0.9, Color(0.80, 0.80, 0.80), 1.0],
	[12.5, 62.0, -182.0, Color(1.00, 0.97, 0.92), 1.4, Color(0.26, 0.48, 0.82), Color(0.74, 0.82, 0.90), Color(0.72, 0.76, 0.74), Color(0.52, 0.52, 0.50), Color(0.80, 0.85, 0.90), 0.8, Color(0.82, 0.84, 0.86), 1.05],
	[15.5, 38.0, -145.0, Color(1.00, 0.92, 0.78), 1.3, Color(0.29, 0.48, 0.76), Color(0.84, 0.80, 0.74), Color(0.74, 0.72, 0.66), Color(0.50, 0.48, 0.43), Color(0.82, 0.78, 0.72), 0.95, Color(0.80, 0.78, 0.74), 1.0],
	[17.5, 14.0, -120.0, Color(1.00, 0.86, 0.70), 1.3, Color(0.30, 0.47, 0.72), Color(0.86, 0.78, 0.68), Color(0.76, 0.71, 0.63), Color(0.50, 0.47, 0.42), Color(0.82, 0.76, 0.68), 1.0, Color(0.78, 0.76, 0.72), 1.0],
	[19.5, 3.0, -95.0, Color(1.00, 0.55, 0.32), 0.8, Color(0.20, 0.28, 0.52), Color(0.95, 0.58, 0.40), Color(0.70, 0.52, 0.42), Color(0.36, 0.30, 0.28), Color(0.80, 0.55, 0.45), 1.1, Color(0.66, 0.58, 0.58), 0.8],
	[20.75, 12.0, -150.0, Color(0.62, 0.55, 0.80), 0.25, Color(0.10, 0.13, 0.30), Color(0.50, 0.30, 0.35), Color(0.30, 0.24, 0.28), Color(0.12, 0.11, 0.14), Color(0.30, 0.22, 0.28), 1.2, Color(0.40, 0.38, 0.52), 0.6],
	[22.0, 38.0, -150.0, Color(0.55, 0.66, 1.00), 0.22, Color(0.025, 0.035, 0.085), Color(0.070, 0.090, 0.160), Color(0.050, 0.060, 0.110), Color(0.025, 0.030, 0.050), Color(0.055, 0.065, 0.115), 1.3, Color(0.21, 0.25, 0.41), 0.55],
]


# The sky for an hour (0..24): {elevation, azimuth, light_colour, light_energy, sky_top, sky_horizon, ground_horizon, ground_bottom, fog_colour, fog_scale,
# ambient_colour, ambient_energy}.
static func at(hour: float) -> Dictionary:
	var h := fposmod(hour, 24.0)
	var a: Array = KEYS[KEYS.size() - 1]
	var b: Array = KEYS[0]
	var a_hour := float(a[0]) - 24.0
	var b_hour := float(b[0]) + 24.0 if h >= float(a[0]) else float(b[0])
	for i in KEYS.size():
		var k: Array = KEYS[i]
		if float(k[0]) <= h:
			a = k
			a_hour = float(k[0])
			b = KEYS[(i + 1) % KEYS.size()]
			b_hour = float(b[0]) + (24.0 if i + 1 >= KEYS.size() else 0.0)
	var f := Geo.smoothstep01((h - a_hour) / maxf(b_hour - a_hour, 0.001))
	return {
		"elevation": lerpf(a[1], b[1], f), "azimuth": lerpf(a[2], b[2], f), "light_colour": (a[3] as Color).lerp(b[3], f), "light_energy": lerpf(a[4], b[4], f),
		"sky_top": (a[5] as Color).lerp(b[5], f), "sky_horizon": (a[6] as Color).lerp(b[6], f), "ground_horizon": (a[7] as Color).lerp(b[7], f),
		"ground_bottom": (a[8] as Color).lerp(b[8], f), "fog_colour": (a[9] as Color).lerp(b[9], f), "fog_scale": lerpf(a[10], b[10], f),
		"ambient_colour": (a[11] as Color).lerp(b[11], f), "ambient_energy": lerpf(a[12], b[12], f),
	}


# Lights the scene for an hour. Returns the fog thickness to multiply the usual density by (the caller owns the density: it fades it indoors).
static func apply(hour: float, sun: DirectionalLight3D, sky: ProceduralSkyMaterial, env: Environment) -> float:
	var p := at(hour)
	sun.rotation_degrees = Vector3(-float(p.elevation), float(p.azimuth), 0.0)
	sun.light_color = p.light_colour
	sun.light_energy = p.light_energy
	sky.sky_top_color = p.sky_top
	sky.sky_horizon_color = p.sky_horizon
	sky.ground_horizon_color = p.ground_horizon
	sky.ground_bottom_color = p.ground_bottom
	env.fog_light_color = p.fog_colour
	env.ambient_light_color = p.ambient_colour
	env.ambient_light_energy = p.ambient_energy
	return float(p.fog_scale)


# The next preset hour after this one (for a button that steps through the day).
static func next_preset(hour: float) -> float:
	for p: Array in PRESETS:
		if float(p[0]) > hour + 0.01 and float(p[0]) - hour < 24.0:
			return float(p[0])
	return float(PRESETS[0][0])


static func label(hour: float) -> String:
	var best := ""
	var best_d := 1e9
	for p: Array in PRESETS:
		var d := absf(fposmod(hour - float(p[0]) + 12.0, 24.0) - 12.0)
		if d < best_d:
			best_d = d
			best = p[1]
	var h := fposmod(hour, 24.0)
	return "%02d:%02d %s" % [int(h), int((h - floor(h)) * 60.0), best]
