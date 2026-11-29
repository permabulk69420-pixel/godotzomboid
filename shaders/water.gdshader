// Calm water for the creek and the lake: opaque (no transparency to pay for), dark, with a slow ripple in the normals and a bright rim
// at grazing angles. The light is the sun and ambient only (the game has no sky reflections), so it reads as dark water with sun glints.
shader_type spatial;
render_mode cull_back;

uniform sampler2D ripple : hint_normal, filter_linear_mipmap, repeat_enable;
uniform vec3 deep_colour : source_color = vec3(0.045, 0.10, 0.11);
uniform vec3 shallow_colour : source_color = vec3(0.14, 0.24, 0.21);
uniform float speed = 0.015;
uniform float strength = 0.55;

void fragment() {
	vec2 uv = UV;
	vec2 a = texture(ripple, uv * 0.09 + vec2(TIME * speed, TIME * speed * 0.55)).xy * 2.0 - 1.0;
	vec2 b = texture(ripple, uv * 0.21 - vec2(TIME * speed * 0.7, TIME * speed * 1.1)).xy * 2.0 - 1.0;
	vec2 w = (a + b) * 0.5 * strength;
	vec3 n_world = normalize(vec3(w.x, 1.0, w.y));
	NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
	float rim = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
	ALBEDO = mix(deep_colour, shallow_colour, 0.25 + 0.75 * rim) * COLOR.rgb;
	ROUGHNESS = 0.05;
	SPECULAR = 0.9;
	METALLIC = 0.0;
}
