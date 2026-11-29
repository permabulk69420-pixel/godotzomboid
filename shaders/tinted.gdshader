// The one surface shader for the whole world (walls, roofs, ground, roads, props).
//
// It does what StandardMaterial3D did for the old street (albedo + normal + packed AO/roughness/metal textures, tiled by UV in metres,
// multiplied by the vertex colours that carry the baked shading) with two differences that let a whole chunk's buildings share a few
// materials instead of one material per house:
//   * a palette tint: UV2.x holds an index into a small palette texture, so every house/prop can have its own paint colours while
//     living in the same mesh and the same draw call;
//   * normal mapping without tangents (derivative based), so merged meshes need no tangent data at all.
//
// kind: leave `albedo_tex` empty for a plain painted surface (palette tint x vertex colour only).
shader_type spatial;
render_mode cull_back;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D orm_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D palette : source_color, filter_nearest, repeat_disable;
uniform vec2 uv_scale = vec2(1.0, 1.0);        // 1 / tile size in metres
uniform float normal_strength = 1.0;
uniform float roughness_mul = 1.0;
uniform float plain_roughness = 0.7;
uniform bool textured = true;
uniform float specular_amount : hint_range(0.0, 1.0) = 0.5;    // 0 for things that should never glint (the far-away trees)

void fragment() {
	vec3 tint = texelFetch(palette, ivec2(int(UV2.x + 0.5), 0), 0).rgb;
	vec3 shade = COLOR.rgb;
	if (textured) {
		vec2 uv = UV * uv_scale;
		ALBEDO = texture(albedo_tex, uv).rgb * tint * shade;
		ROUGHNESS = clamp(texture(orm_tex, uv).g * roughness_mul, 0.04, 1.0);
		// normal map without precomputed tangents: build the tangent frame from screen-space derivatives
		vec3 nt = texture(normal_tex, uv).xyz * 2.0 - 1.0;
		nt.xy *= normal_strength;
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
	} else {
		ALBEDO = tint * shade;
		ROUGHNESS = plain_roughness;
	}
	SPECULAR = specular_amount;
}
