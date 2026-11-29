// The ground: the lawn texture blended with a second one (forest floor, earth) by the vertex colour's alpha, so woods have leaf litter
// under them, steep slopes and shores go earthy, and open meadows stay grass. Everything else is as in tinted.gdshader: palette tint,
// the baked shading in the vertex colour's rgb, tangent-free normal mapping by screen-space derivatives.
//
// COLOR.a is the share of the first texture (1 = pure lawn, which is what every other mesh that uses this material has).
shader_type spatial;
render_mode cull_back;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D orm_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D albedo_tex_b : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex_b : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D palette : source_color, filter_nearest, repeat_disable;
uniform vec2 uv_scale = vec2(1.0, 1.0);        // 1 / tile size in metres
uniform vec2 uv_scale_b = vec2(1.0, 1.0);
uniform float normal_strength = 1.0;
uniform float roughness_mul = 1.0;

void fragment() {
	vec3 tint = texelFetch(palette, ivec2(int(UV2.x + 0.5), 0), 0).rgb;
	vec3 shade = COLOR.rgb;
	float wa = COLOR.a;
	vec2 uv = UV * uv_scale;
	vec2 uvb = UV * uv_scale_b;
	vec3 albedo = mix(texture(albedo_tex_b, uvb).rgb, texture(albedo_tex, uv).rgb, wa);
	vec3 nt = mix(texture(normal_tex_b, uvb).xyz, texture(normal_tex, uv).xyz, wa);
	ALBEDO = albedo * tint * shade;
	ROUGHNESS = clamp(texture(orm_tex, uv).g * roughness_mul, 0.04, 1.0);
	nt = nt * 2.0 - 1.0;
	nt.xy *= normal_strength;
	// normal mapping without precomputed tangents: build the tangent frame from screen-space derivatives (see tinted.gdshader)
	vec3 dp1 = dFdx(VERTEX);
	vec3 dp2 = dFdy(VERTEX);
	vec2 duv1 = dFdx(uv);
	vec2 duv2 = dFdy(uv);
	vec3 dp2perp = cross(dp2, NORMAL);
	vec3 dp1perp = cross(NORMAL, dp1);
	// This yields T = dP/du and B = dP/dv, but negated whenever the screen's Y axis runs the other way (Godot flips it for render
	// targets, and headset swapchains may too). Whether it is flipped can be read off the geometry itself: for a surface facing us,
	// (dFdx(P) x dFdy(P)) points at us only when the axes are the usual way round.
	float flip = dot(cross(dp1, dp2), NORMAL) >= 0.0 ? 1.0 : -1.0;
	vec3 T = (dp2perp * duv1.x + dp1perp * duv2.x) * flip;
	vec3 B = (dp2perp * duv1.y + dp1perp * duv2.y) * flip;
	float invmax = inversesqrt(max(max(dot(T, T), dot(B, B)), 1e-12));
	// normal maps are OpenGL style (green = up the picture) and the picture's top is v = 0, so "up the picture" is -v
	NORMAL = normalize(mat3(T * invmax, -B * invmax, NORMAL) * nt);
}
