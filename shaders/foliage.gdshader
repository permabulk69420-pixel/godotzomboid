// Trees, bushes, grass and ivy. Leaf cards are cut out by the texture's alpha (alpha-to-coverage smooths the edges under MSAA).
// A tree's bark and leaves live in ONE mesh surface, told apart by UV2.y (0 = bark, tiled by UV in metres; 1 = a leaf card with its own
// 0..1 UV), so a whole tree is a single draw call. Grass and ivy meshes are all "leaf" (UV2.y = 1). Vertex colours hold the baked shading.
shader_type spatial;
render_mode cull_disabled, alpha_to_coverage;

uniform sampler2D leaf_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D bark_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec2 bark_scale = vec2(1.0, 1.0);
uniform float scissor = 0.5;
uniform float leaf_roughness = 0.85;

void fragment() {
	if (UV2.y > 0.5) {
		vec4 t = texture(leaf_tex, UV);
		ALBEDO = t.rgb * COLOR.rgb;
		ALPHA = t.a;
		ALPHA_SCISSOR_THRESHOLD = scissor;
		ROUGHNESS = leaf_roughness;
		SPECULAR = 0.2;
	} else {
		ALBEDO = texture(bark_tex, UV * bark_scale).rgb * COLOR.rgb;
		ALPHA = 1.0;
		ROUGHNESS = 0.9;
		SPECULAR = 0.3;
	}
}
