# The time of day: every hour of the day gives a sane sky, hours blend smoothly into each other (no jumps), the golden hour is exactly the look the
# game has always started in, and the button that steps through the day visits every preset and comes back round.
# Run with  godot --headless -s res://tests/sky_cycle.gd
extends SceneTree

var failures := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL: ", what)


func _initialize() -> void:
	# the golden hour is the original set-up of the scene
	var golden := SkyCycle.at(SkyCycle.HOUR_DEFAULT)
	check(is_equal_approx(golden.elevation, 14.0) and is_equal_approx(golden.azimuth, -120.0), "the golden hour has the sun where the game always put it")
	check((golden.light_colour as Color).is_equal_approx(Color(1.0, 0.86, 0.70)) and is_equal_approx(golden.light_energy, 1.3), "the golden hour has the usual sunlight")
	check((golden.sky_top as Color).is_equal_approx(Color(0.30, 0.47, 0.72)) and (golden.fog_colour as Color).is_equal_approx(Color(0.82, 0.76, 0.68)), "the golden hour has the usual sky and fog")
	check(is_equal_approx(golden.fog_scale, 1.0) and is_equal_approx(golden.ambient_energy, 1.0), "the golden hour has the usual fog and ambient light")
	# every minute of the day is a sane sky, and it changes gently from one minute to the next
	var worst_light := 0.0
	var worst_colour := 0.0
	var previous := SkyCycle.at(0.0)
	var brightest := 0.0
	var darkest := 1e9
	for minute in range(1, 24 * 60 + 1):
		var p := SkyCycle.at(float(minute) / 60.0)
		for key in ["elevation", "azimuth", "light_energy", "fog_scale", "ambient_energy"]:
			check(is_finite(float(p[key])), "'%s' is finite at minute %d" % [key, minute])
		check(float(p.light_energy) >= 0.0 and float(p.light_energy) <= 2.0, "the light is within range at minute %d" % minute)
		worst_light = maxf(worst_light, absf(float(p.light_energy) - float(previous.light_energy)))
		for key in ["sky_top", "sky_horizon", "fog_colour", "ambient_colour", "light_colour"]:
			var a: Color = p[key]
			var b: Color = previous[key]
			worst_colour = maxf(worst_colour, absf(a.r - b.r) + absf(a.g - b.g) + absf(a.b - b.b))
		brightest = maxf(brightest, float(p.light_energy))
		darkest = minf(darkest, float(p.light_energy))
		previous = p
	check(worst_light < 0.02, "the light changes by less than 0.02 a minute (worst %.4f)" % worst_light)
	check(worst_colour < 0.05, "colours change gently from minute to minute (worst %.4f)" % worst_colour)
	check(brightest > 1.1 and darkest < 0.3, "there is a bright day and a dark night (%.2f to %.2f)" % [darkest, brightest])
	check(SkyCycle.at(24.0).hash() == SkyCycle.at(0.0).hash(), "24:00 is midnight again")
	check(SkyCycle.at(-1.0).hash() == SkyCycle.at(23.0).hash(), "hours before midnight wrap round")
	# stepping through the day
	var hour := 6.0
	var seen := {}
	for i in SkyCycle.PRESETS.size() + 1:
		hour = SkyCycle.next_preset(hour)
		seen[hour] = true
	check(seen.size() == SkyCycle.PRESETS.size(), "stepping visits every preset and comes back round (%d of %d)" % [seen.size(), SkyCycle.PRESETS.size()])
	check(SkyCycle.next_preset(23.0) == float(SkyCycle.PRESETS[0][0]), "after the night comes the sunrise")
	check(SkyCycle.label(17.5).ends_with("Golden hour") and SkyCycle.label(23.0).ends_with("Night"), "labels name the time of day (%s, %s)" % [SkyCycle.label(17.5), SkyCycle.label(23.0)])
	# applying it lights a scene
	var sun := DirectionalLight3D.new()
	var sky := ProceduralSkyMaterial.new()
	var env := Environment.new()
	var fog := SkyCycle.apply(23.0, sun, sky, env)
	check(fog > 1.0 and sun.light_energy < 0.5 and sky.sky_top_color.v < 0.2, "applying night darkens the sun, the sky and thickens the fog")
	fog = SkyCycle.apply(SkyCycle.HOUR_DEFAULT, sun, sky, env)
	check(is_equal_approx(fog, 1.0) and is_equal_approx(sun.light_energy, 1.3) and env.fog_light_color.is_equal_approx(Color(0.82, 0.76, 0.68)), "applying the golden hour restores the original look")
	sun.free()
	if failures == 0:
		print("sky_cycle: all good")
	quit(1 if failures > 0 else 0)
