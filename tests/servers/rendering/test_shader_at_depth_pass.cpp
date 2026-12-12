/**************************************************************************/
/*  test_shader_at_depth_pass.cpp                                         */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/
/* Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md). */
/* Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.                  */
/*                                                                        */
/* Permission is hereby granted, free of charge, to any person obtaining  */
/* a copy of this software and associated documentation files (the        */
/* "Software"), to deal in the Software without restriction, including    */
/* without limitation the rights to use, copy, modify, merge, publish,    */
/* distribute, sublicense, and/or sell copies of the Software, and to     */
/* permit persons to whom the Software is furnished to do so, subject to  */
/* the following conditions:                                              */
/*                                                                        */
/* The above copyright notice and this permission notice shall be         */
/* included in all copies or substantial portions of the Software.        */
/*                                                                        */
/* THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,        */
/* EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF     */
/* MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. */
/* IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY   */
/* CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,   */
/* TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE      */
/* SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.                 */
/**************************************************************************/

#include "tests/test_macros.h"

TEST_FORCE_LINK(test_shader_at_depth_pass)

#include "servers/rendering/shader_compiler.h"
#include "servers/rendering/shader_language.h"
#include "servers/rendering/shader_types.h"

#include "modules/modules_enabled.gen.h" // IWYU pragma: keep. Needed for MODULE_GLSLANG_ENABLED.

#if defined(VULKAN_ENABLED) && defined(MODULE_GLSLANG_ENABLED)
#include "servers/rendering/renderer_rd/shaders/forward_clustered/scene_forward_clustered.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/forward_mobile/scene_forward_mobile.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/scene_forward_at_depth_pass_inc.glsl.gen.h"

#include "modules/glslang/shader_compile.h"

#include <thirdparty/re-spirv/re-spirv.h>
#endif

namespace TestShaderAtDepthPass {

ShaderLanguage::ShaderCompileInfo spatial_compile_info() {
	ShaderTypes *shader_types = ShaderTypes::get_singleton();
	REQUIRE(shader_types != nullptr);

	ShaderLanguage::ShaderCompileInfo info;
	info.functions = shader_types->get_functions(RSE::SHADER_SPATIAL);
	info.render_modes = shader_types->get_modes(RSE::SHADER_SPATIAL);
	info.stencil_modes = shader_types->get_stencil_modes(RSE::SHADER_SPATIAL);
	info.shader_types = shader_types->get_types();
	return info;
}

// Uses AT_DEPTH_PASS in a global constant, a helper function and every stage.
const char *SHADER_USING_AT_DEPTH_PASS = R"(
shader_type spatial;

const bool SKIP_COLOR = AT_DEPTH_PASS;

bool skip_color() {
	return AT_DEPTH_PASS;
}

void vertex() {
	if (!SKIP_COLOR) {
		COLOR = vec4(1.0);
	}
}

void fragment() {
	if (!skip_color()) {
		ALBEDO = vec3(0.5);
	}
}

void light() {
	if (!AT_DEPTH_PASS) {
		DIFFUSE_LIGHT += ATTENUATION * LIGHT_COLOR;
	}
}
)";

TEST_CASE("[ShaderLanguage] AT_DEPTH_PASS is a constant spatial built-in") {
	ShaderLanguage sl;
	CHECK_MESSAGE(sl.compile(SHADER_USING_AT_DEPTH_PASS, spatial_compile_info()) == OK, sl.get_error_text());

	ERR_PRINT_OFF;
	CHECK_MESSAGE(sl.compile(R"(
shader_type spatial;

void fragment() {
	AT_DEPTH_PASS = true;
}
)",
						  spatial_compile_info()) != OK,
			"AT_DEPTH_PASS must be read-only.");
	ERR_PRINT_ON;
}

TEST_CASE("[ShaderCompiler] AT_DEPTH_PASS is emitted under its own name") {
	ShaderCompiler::DefaultIdentifierActions actions;
	// Every renderer renames AT_DEPTH_PASS to the macro its scene shaders define.
	actions.renames["AT_DEPTH_PASS"] = "AT_DEPTH_PASS";
	ShaderCompiler compiler;
	compiler.initialize(actions);

	ShaderCompiler::IdentifierActions identifier_actions;
	identifier_actions.entry_point_stages["vertex"] = ShaderCompiler::STAGE_VERTEX;
	identifier_actions.entry_point_stages["fragment"] = ShaderCompiler::STAGE_FRAGMENT;
	identifier_actions.entry_point_stages["light"] = ShaderCompiler::STAGE_FRAGMENT;

	ShaderCompiler::GeneratedCode gen_code;
	REQUIRE(compiler.compile(RSE::SHADER_SPATIAL, SHADER_USING_AT_DEPTH_PASS, &identifier_actions, "", gen_code) == OK);

	const String fragment_globals = gen_code.stage_globals[ShaderCompiler::STAGE_FRAGMENT];
	CHECK(fragment_globals.contains("m_SKIP_COLOR=AT_DEPTH_PASS;"));
	CHECK(fragment_globals.contains("return AT_DEPTH_PASS;"));
	CHECK(gen_code.code["light"].contains("AT_DEPTH_PASS"));
	CHECK_FALSE(fragment_globals.contains("m_AT_DEPTH_PASS"));
	CHECK_FALSE(gen_code.code["light"].contains("m_AT_DEPTH_PASS"));
}

#if defined(VULKAN_ENABLED) && defined(MODULE_GLSLANG_ENABLED)

struct Variant {
	String defines;
	bool at_depth_pass = false;
};

// The variants SceneShaderForwardClustered::init() creates.
Vector<Variant> forward_clustered_variants() {
	Vector<Variant> variants;
	for (const String ubershader : { "", "\n#define UBERSHADER\n" }) {
		variants.push_back({ ubershader + "\n#define MODE_RENDER_DEPTH\n", true });
		variants.push_back({ ubershader + "\n#define MODE_RENDER_DEPTH\n#define MODE_DUAL_PARABOLOID\n", true });
		variants.push_back({ ubershader + "\n#define MODE_RENDER_DEPTH\n#define MODE_RENDER_NORMAL_ROUGHNESS\n", true });
		variants.push_back({ ubershader + "\n#define MODE_RENDER_DEPTH\n#define MODE_RENDER_NORMAL_ROUGHNESS\n#define MODE_RENDER_VOXEL_GI\n", true });
		variants.push_back({ ubershader + "\n#define USE_MULTIVIEW\n#define MODE_RENDER_DEPTH\n", true });
		variants.push_back({ ubershader + "\n#define USE_MULTIVIEW\n#define MODE_RENDER_DEPTH\n#define MODE_RENDER_NORMAL_ROUGHNESS\n", true });
		variants.push_back({ ubershader + "\n#define USE_MULTIVIEW\n#define MODE_RENDER_DEPTH\n#define MODE_RENDER_NORMAL_ROUGHNESS\n#define MODE_RENDER_VOXEL_GI\n", true });
		variants.push_back({ ubershader + "\n#define MODE_RENDER_DEPTH\n#define MODE_RENDER_MATERIAL\n", false });
		variants.push_back({ ubershader + "\n#define MODE_RENDER_DEPTH\n#define MODE_RENDER_SDF\n", false });
	}

	const char *color_pass_flags[] = {
		"\n#define UBERSHADER\n",
		"\n#define MODE_SEPARATE_SPECULAR\n",
		"\n#define USE_LIGHTMAP\n",
		"\n#define USE_MULTIVIEW\n",
		"\n#define MOTION_VECTORS\n",
	};
	constexpr int color_pass_flag_count = std_size(color_pass_flags);
	for (int i = 0; i < (1 << color_pass_flag_count); i++) {
		String defines;
		for (int j = 0; j < color_pass_flag_count; j++) {
			if (i & (1 << j)) {
				defines += color_pass_flags[j];
			}
		}
		variants.push_back({ defines, false });
	}
	return variants;
}

// The variants SceneShaderForwardMobile::init() creates.
Vector<Variant> forward_mobile_variants() {
	Vector<Variant> variants;
	for (const String fp16 : { "", "\n#define EXPLICIT_FP16\n" }) {
		for (const String ubershader : { "", "\n#define UBERSHADER\n" }) {
			const String base = fp16 + ubershader;
			variants.push_back({ base, false });
			variants.push_back({ base + "\n#define USE_LIGHTMAP\n", false });
			variants.push_back({ base + "\n#define MODE_RENDER_DEPTH\n#define SHADOW_PASS\n", true });
			variants.push_back({ base + "\n#define MODE_RENDER_DEPTH\n#define MODE_DUAL_PARABOLOID\n#define SHADOW_PASS\n", true });
			variants.push_back({ base + "\n#define MODE_RENDER_DEPTH\n#define MODE_RENDER_MATERIAL\n", false });
			variants.push_back({ base + "\n#define USE_MULTIVIEW\n", false });
			variants.push_back({ base + "\n#define USE_MULTIVIEW\n#define USE_LIGHTMAP\n", false });
			variants.push_back({ base + "\n#define USE_MULTIVIEW\n#define MODE_RENDER_DEPTH\n#define SHADOW_PASS\n", true });
			variants.push_back({ base + "\n#define USE_MULTIVIEW\n#define MODE_RENDER_MOTION_VECTORS\n", false });
		}
	}
	return variants;
}

// The general defines the Forward+ and Mobile renderers pass to their scene shader.
const char *SCENE_SHADER_GENERAL_DEFINES = R"(
#define MAX_ROUGHNESS_LOD 7.0
#define SDFGI_OCT_SIZE 5
#define MAX_DIRECTIONAL_LIGHT_DATA_STRUCTS 8
#define MAX_LIGHTMAP_TEXTURES 8
#define MAX_LIGHTMAPS 8
#define MATERIAL_UNIFORM_SET 3
)";

Vector<uint8_t> compile_stage(RenderingDeviceCommons::ShaderStage p_stage, const String &p_source, String &r_error) {
	return compile_glslang_shader(p_stage, p_source, RenderingDeviceCommons::SHADER_LANGUAGE_VULKAN_VERSION_1_1, RenderingDeviceCommons::SHADER_SPIRV_VERSION_1_3, &r_error);
}

// Builds the vertex and fragment stages of every variant of a scene shader, with code that
// only compiles if AT_DEPTH_PASS is a constant with the value the variant expects.
void check_scene_shader_variants(ShaderRD &p_shader, const Vector<Variant> &p_variants) {
	Vector<ShaderRD::VariantDefine> variant_defines;
	for (const Variant &variant : p_variants) {
		variant_defines.push_back(ShaderRD::VariantDefine(0, variant.defines, true));
	}
	p_shader.initialize(variant_defines, SCENE_SHADER_GENERAL_DEFINES);
	const RID version = p_shader.version_create(false);

	const RenderingDeviceCommons::ShaderStage stages[] = { RenderingDeviceCommons::SHADER_STAGE_VERTEX, RenderingDeviceCommons::SHADER_STAGE_FRAGMENT };
	for (int i = 0; i < p_variants.size(); i++) {
		const Vector<String> sources = p_shader.version_build_variant_stage_sources(version, i);
		REQUIRE(sources.size() == RenderingDeviceCommons::SHADER_STAGE_MAX);
		for (const RenderingDeviceCommons::ShaderStage stage : stages) {
			INFO(vformat("Stage %d of the variant with these defines:\n%s", stage, p_variants[i].defines));
			// A negative array size fails to compile.
			const String check = vformat("\nconst bool at_depth_pass_check = AT_DEPTH_PASS;\nint at_depth_pass_is_%s[at_depth_pass_check == %s ? 1 : -1];\n",
					p_variants[i].at_depth_pass ? "true" : "false", p_variants[i].at_depth_pass ? "true" : "false");
			String error;
			CHECK_MESSAGE(!compile_stage(stage, sources[stage] + check, error).is_empty(), error);
		}
	}

	p_shader.version_free(version);
}

TEST_CASE("[SceneForwardClustered] AT_DEPTH_PASS has the expected value in every scene shader variant") {
	SceneForwardClusteredShaderRD shader;
	check_scene_shader_variants(shader, forward_clustered_variants());
}

TEST_CASE("[SceneForwardMobile] AT_DEPTH_PASS has the expected value in every scene shader variant") {
	SceneForwardMobileShaderRD shader;
	check_scene_shader_variants(shader, forward_mobile_variants());
}

constexpr uint32_t SPIRV_MAGIC = 0x07230203;
constexpr uint32_t SPIRV_HEADER_WORD_COUNT = 5;
constexpr uint32_t SPIRV_OP_IMAGE_SAMPLE_IMPLICIT_LOD = 87;
constexpr uint32_t SPIRV_OP_IMAGE_SAMPLE_EXPLICIT_LOD = 88;

// Optimizes SPIR-V with re-spirv like the Vulkan driver does, and returns how many texture reads are left.
// Returns -1 if the shader can't be optimized or parsed.
int count_texture_reads_after_optimization(const Vector<uint8_t> &p_spirv) {
	const respv::Shader shader(p_spirv.ptr(), p_spirv.size(), false);
	std::vector<uint8_t> optimized;
	if (shader.empty() || !respv::Optimizer::run(shader, nullptr, 0, optimized)) {
		return -1;
	}
	if (optimized.size() < SPIRV_HEADER_WORD_COUNT * sizeof(uint32_t) || optimized.size() % sizeof(uint32_t) != 0) {
		return -1;
	}

	LocalVector<uint32_t> words;
	words.resize(optimized.size() / sizeof(uint32_t));
	memcpy(words.ptr(), optimized.data(), optimized.size());
	if (words[0] != SPIRV_MAGIC) {
		return -1;
	}

	int reads = 0;
	// Each instruction starts with a word holding its word count and opcode.
	for (uint32_t i = SPIRV_HEADER_WORD_COUNT; i < words.size();) {
		const uint32_t word_count = words[i] >> 16;
		const uint32_t opcode = words[i] & 0xffff;
		if (word_count == 0 || i + word_count > words.size()) {
			return -1;
		}
		if (opcode == SPIRV_OP_IMAGE_SAMPLE_IMPLICIT_LOD || opcode == SPIRV_OP_IMAGE_SAMPLE_EXPLICIT_LOD) {
			reads++;
		}
		i += word_count;
	}
	return reads;
}

// Like a material that varies its vertex color, colors its albedo, and writes normal and roughness,
// which the normal-roughness prepass still needs.
const char *VERTEX_STAGE = R"(
layout(set = 0, binding = 0) uniform sampler2D color_variation_texture;
layout(location = 0) out vec4 color;

void main() {
	color = vec4(1.0);
	if (!AT_DEPTH_PASS) {
		color = textureLod(color_variation_texture, vec2(0.5), 0.0);
	}
	gl_Position = vec4(0.0, 0.0, 0.0, 1.0);
}
)";

const char *FRAGMENT_STAGE = R"(
layout(set = 0, binding = 0) uniform sampler2D albedo_texture;
layout(set = 0, binding = 1) uniform sampler2D normal_roughness_texture;
layout(location = 0) in vec4 color;
layout(location = 0) out vec4 albedo_output;
layout(location = 1) out vec4 normal_roughness_output;

void main() {
	albedo_output = color;
	if (!AT_DEPTH_PASS) {
		albedo_output *= texture(albedo_texture, vec2(0.5));
	}
	normal_roughness_output = texture(normal_roughness_texture, vec2(0.5));
}
)";

TEST_CASE("[SceneForward] Depth passes compile out the texture reads AT_DEPTH_PASS skips") {
	Vector<Variant> variants = forward_clustered_variants();
	variants.append_array(forward_mobile_variants());

	for (const Variant &variant : variants) {
		INFO(vformat("Variant with these defines:\n%s", variant.defines));
		const String header = "#version 450\n" + variant.defines + "\n" + String(scene_forward_at_depth_pass_inc_shader_glsl);
		String error;

		const Vector<uint8_t> vertex = compile_stage(RenderingDeviceCommons::SHADER_STAGE_VERTEX, header + VERTEX_STAGE, error);
		REQUIRE_MESSAGE(!vertex.is_empty(), error);
		CHECK(count_texture_reads_after_optimization(vertex) == (variant.at_depth_pass ? 0 : 1));

		// The normal and roughness read is kept in every variant.
		const Vector<uint8_t> fragment = compile_stage(RenderingDeviceCommons::SHADER_STAGE_FRAGMENT, header + FRAGMENT_STAGE, error);
		REQUIRE_MESSAGE(!fragment.is_empty(), error);
		CHECK(count_texture_reads_after_optimization(fragment) == (variant.at_depth_pass ? 1 : 2));
	}
}

#endif // defined(VULKAN_ENABLED) && defined(MODULE_GLSLANG_ENABLED)

} // namespace TestShaderAtDepthPass
