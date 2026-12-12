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

#include "servers/rendering/shader_language.h"
#include "servers/rendering/shader_types.h"

#include "modules/modules_enabled.gen.h" // IWYU pragma: keep. Needed for MODULE_GLSLANG_ENABLED.

#if defined(VULKAN_ENABLED) && defined(MODULE_GLSLANG_ENABLED)
#include "servers/rendering/renderer_rd/shaders/scene_forward_at_depth_pass_inc.glsl.gen.h"

#include "modules/glslang/shader_compile.h"

#include <thirdparty/re-spirv/re-spirv.h>
#endif

namespace TestShaderAtDepthPass {

Error compile_spatial_shader(const String &p_code, String &r_error) {
	ShaderTypes *shader_types = ShaderTypes::get_singleton();
	REQUIRE(shader_types != nullptr);

	ShaderLanguage::ShaderCompileInfo info;
	info.functions = shader_types->get_functions(RSE::SHADER_SPATIAL);
	info.render_modes = shader_types->get_modes(RSE::SHADER_SPATIAL);
	info.stencil_modes = shader_types->get_stencil_modes(RSE::SHADER_SPATIAL);
	info.shader_types = shader_types->get_types();

	ShaderLanguage sl;
	const Error err = sl.compile(p_code, info);
	r_error = sl.get_error_text();
	return err;
}

TEST_CASE("[ShaderLanguage] AT_DEPTH_PASS is a constant spatial built-in") {
	String error;

	CHECK(compile_spatial_shader(R"(
shader_type spatial;

uniform sampler2D albedo_texture;

void vertex() {
	if (!AT_DEPTH_PASS) {
		COLOR = vec4(1.0);
	}
}

void fragment() {
	if (!AT_DEPTH_PASS) {
		ALBEDO = texture(albedo_texture, UV).rgb;
	}
}
)",
				  error) == OK);
	CHECK_MESSAGE(error.is_empty(), error);

	ERR_PRINT_OFF;
	CHECK_MESSAGE(compile_spatial_shader(R"(
shader_type spatial;

void fragment() {
	AT_DEPTH_PASS = true;
}
)",
						  error) != OK,
			"AT_DEPTH_PASS must be read-only.");
	ERR_PRINT_ON;
}

#if defined(VULKAN_ENABLED) && defined(MODULE_GLSLANG_ENABLED)

constexpr uint32_t SPIRV_OP_IMAGE_SAMPLE_IMPLICIT_LOD = 87;

// Compiles a fragment shader that reads a texture only when AT_DEPTH_PASS is false, optimizes it with re-spirv
// like the Vulkan driver does, and returns how many texture reads are left. Returns -1 if it fails to compile.
int count_texture_reads(const String &p_variant_defines) {
	const String source = String("#version 450\n") + p_variant_defines + "\n" + String(scene_forward_at_depth_pass_inc_shader_glsl) + R"(
// A global constant can only be initialized with a constant expression.
const bool at_depth_pass = AT_DEPTH_PASS;

layout(set = 0, binding = 0) uniform sampler2D albedo_texture;
layout(location = 0) out vec4 frag_color;

void main() {
	frag_color = vec4(0.0);
	if (!at_depth_pass) {
		frag_color = texture(albedo_texture, vec2(0.5));
	}
}
)";

	String error;
	const Vector<uint8_t> spirv = compile_glslang_shader(RenderingDeviceCommons::SHADER_STAGE_FRAGMENT, source, RenderingDeviceCommons::SHADER_LANGUAGE_VULKAN_VERSION_1_1, RenderingDeviceCommons::SHADER_SPIRV_VERSION_1_3, &error);
	if (spirv.is_empty()) {
		MESSAGE(error);
		return -1;
	}

	const respv::Shader shader(spirv.ptr(), spirv.size(), false);
	std::vector<uint8_t> optimized;
	if (shader.empty() || !respv::Optimizer::run(shader, nullptr, 0, optimized)) {
		MESSAGE("re-spirv failed to optimize the shader.");
		return -1;
	}

	const uint32_t *words = reinterpret_cast<const uint32_t *>(optimized.data());
	const uint32_t word_count = optimized.size() / sizeof(uint32_t);
	int reads = 0;
	// Skip the 5-word module header; each instruction starts with its word count and opcode.
	for (uint32_t i = 5; i < word_count;) {
		const uint32_t instruction_word_count = words[i] >> 16;
		if ((words[i] & 0xffff) == SPIRV_OP_IMAGE_SAMPLE_IMPLICIT_LOD) {
			reads++;
		}
		if (instruction_word_count == 0) {
			return -1;
		}
		i += instruction_word_count;
	}
	return reads;
}

TEST_CASE("[SceneForward] AT_DEPTH_PASS is true only in the variants that don't output color") {
	// The defines of the Forward+ and Mobile scene shader variants.
	struct Variant {
		const char *name;
		const char *defines;
		bool at_depth_pass;
	};
	const Variant variants[] = {
		{ "color", "", false },
		{ "color with motion vectors", "#define MOTION_VECTORS", false },
		{ "depth", "#define MODE_RENDER_DEPTH", true },
		{ "depth, dual paraboloid", "#define MODE_RENDER_DEPTH\n#define MODE_DUAL_PARABOLOID", true },
		{ "depth, multiview", "#define USE_MULTIVIEW\n#define MODE_RENDER_DEPTH", true },
		{ "depth with normal and roughness", "#define MODE_RENDER_DEPTH\n#define MODE_RENDER_NORMAL_ROUGHNESS", true },
		{ "depth with normal, roughness and VoxelGI", "#define MODE_RENDER_DEPTH\n#define MODE_RENDER_NORMAL_ROUGHNESS\n#define MODE_RENDER_VOXEL_GI", true },
		{ "shadow (Mobile)", "#define MODE_RENDER_DEPTH\n#define SHADOW_PASS", true },
		{ "depth with material", "#define MODE_RENDER_DEPTH\n#define MODE_RENDER_MATERIAL", false },
		{ "depth with SDF", "#define MODE_RENDER_DEPTH\n#define MODE_RENDER_SDF", false },
	};

	for (const Variant &variant : variants) {
		INFO(String(variant.name));
		CHECK(count_texture_reads(variant.defines) == (variant.at_depth_pass ? 0 : 1));
	}
}

#endif // defined(VULKAN_ENABLED) && defined(MODULE_GLSLANG_ENABLED)

} // namespace TestShaderAtDepthPass
