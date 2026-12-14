/**************************************************************************/
/*  test_scene_forward_clustered_lighting.cpp                             */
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

TEST_FORCE_LINK(test_scene_forward_clustered_lighting)

#include "modules/modules_enabled.gen.h" // IWYU pragma: keep. Needed for MODULE_GLSLANG_ENABLED.

#if defined(RD_ENABLED) && defined(MODULE_GLSLANG_ENABLED)

#include "servers/rendering/renderer_rd/cluster_builder_rd.h"
#include "servers/rendering/renderer_rd/forward_clustered/scene_shader_forward_clustered.h"
#include "servers/rendering/renderer_rd/shaders/forward_clustered/scene_forward_clustered.glsl.gen.h"

#include "modules/glslang/shader_compile.h"

namespace TestSceneForwardClusteredLighting {

// The general defines the Forward+ renderer passes to its scene shader.
const char *SCENE_SHADER_GENERAL_DEFINES = R"(
#define MAX_ROUGHNESS_LOD 7.0
#define SDFGI_OCT_SIZE 5
#define MAX_DIRECTIONAL_LIGHT_DATA_STRUCTS 8
#define MAX_LIGHTMAP_TEXTURES 8
#define MAX_LIGHTMAPS 8
#define MATERIAL_UNIFORM_SET 3
)";

// Builds the stage sources of the color pass variant of the Forward+ scene shader with the given defines.
Vector<String> build_color_pass_sources(const String &p_defines) {
	SceneForwardClusteredShaderRD shader;
	Vector<ShaderRD::VariantDefine> variant_defines;
	variant_defines.push_back(ShaderRD::VariantDefine(0, p_defines, true));
	shader.initialize(variant_defines, SCENE_SHADER_GENERAL_DEFINES);
	const RID version = shader.version_create(false);
	const Vector<String> sources = shader.version_build_variant_stage_sources(version, 0);
	shader.version_free(version);
	return sources;
}

String without_whitespace(const String &p_source) {
	return p_source.replace(" ", "").replace("\t", "").replace("\n", "").replace("\r", "");
}

bool compiles(RenderingDeviceCommons::ShaderStage p_stage, const String &p_source, String &r_error) {
	return !compile_glslang_shader(p_stage, p_source, RenderingDeviceCommons::SHADER_LANGUAGE_VULKAN_VERSION_1_1, RenderingDeviceCommons::SHADER_SPIRV_VERSION_1_3, &r_error).is_empty();
}

TEST_CASE("[SceneForwardClustered] The scene shader reads each cluster element type's flag from its ClusterBuilderRD::ElementType bit") {
	const Vector<String> sources = build_color_pass_sources("");
	REQUIRE(sources.size() == RenderingDeviceCommons::SHADER_STAGE_MAX);

	// A negative array size fails to compile.
	const String check = vformat(R"(
int omni_light_check[CLUSTER_ELEMENT_FLAGS_OMNI_LIGHT == %d ? 1 : -1];
int spot_light_check[CLUSTER_ELEMENT_FLAGS_SPOT_LIGHT == %d ? 1 : -1];
int decal_check[CLUSTER_ELEMENT_FLAGS_DECAL == %d ? 1 : -1];
)",
			1 << ClusterBuilderRD::ELEMENT_TYPE_OMNI_LIGHT, 1 << ClusterBuilderRD::ELEMENT_TYPE_SPOT_LIGHT, 1 << ClusterBuilderRD::ELEMENT_TYPE_DECAL);
	String error;
	CHECK_MESSAGE(compiles(RenderingDeviceCommons::SHADER_STAGE_FRAGMENT, sources[RenderingDeviceCommons::SHADER_STAGE_FRAGMENT] + check, error), error);
}

TEST_CASE("[SceneForwardClustered] The scene shader reads the positional light and reflection probe specializations from their bits") {
	using ShaderSpecialization = RendererSceneRenderImplementation::SceneShaderForwardClustered::ShaderSpecialization;
	const Vector<String> sources = build_color_pass_sources("");
	REQUIRE(sources.size() == RenderingDeviceCommons::SHADER_STAGE_MAX);
	const String fragment = without_whitespace(sources[RenderingDeviceCommons::SHADER_STAGE_FRAGMENT]);

	ShaderSpecialization specialization = {};
	specialization.cluster_has_positional_light = true;
	CHECK(specialization.packed_1 == 1u << 6);
	CHECK(fragment.contains("boolsc_cluster_has_positional_light(){return((sc_packed_1()>>6)&1U)!=0;}"));

	specialization = {};
	specialization.cluster_has_reflection_probe = true;
	CHECK(specialization.packed_1 == 1u << 7);
	CHECK(fragment.contains("boolsc_cluster_has_reflection_probe(){return((sc_packed_1()>>7)&1U)!=0;}"));
}

TEST_CASE("[SceneForwardClustered] The color pass compiles with each material feature that keeps directional shadows on back faces") {
	const char *material_defines[] = {
		"#define LIGHT_BACKLIGHT_USED\n",
		"#define LIGHT_TRANSMITTANCE_USED\n",
		"#define LIGHT_RIM_USED\n",
		"#define LIGHT_CLEARCOAT_USED\n",
		"#define LIGHT_CODE_USED\n",
		"#define DIFFUSE_LAMBERT_WRAP\n",
		"#define DIFFUSE_TOON\n",
		"#define SPECULAR_TOON\n",
		"#define USE_SHADOW_TO_OPACITY\n",
		"#define DEBUG_DRAW_PSSM_SPLITS\n",
		"#define USE_VERTEX_LIGHTING\n",
	};
	for (const String lightmap : { "", "#define USE_LIGHTMAP\n" }) {
		for (const char *material_define : material_defines) {
			const String defines = "\n" + lightmap + material_define;
			INFO(vformat("Variant with these defines:%s", defines));
			const Vector<String> sources = build_color_pass_sources(defines);
			REQUIRE(sources.size() == RenderingDeviceCommons::SHADER_STAGE_MAX);
			for (const RenderingDeviceCommons::ShaderStage stage : { RenderingDeviceCommons::SHADER_STAGE_VERTEX, RenderingDeviceCommons::SHADER_STAGE_FRAGMENT }) {
				String error;
				CHECK_MESSAGE(compiles(stage, sources[stage], error), error);
			}
		}
	}
}

TEST_CASE("[SceneForwardClustered] The color pass compiles with each feature around the GI buffer mix") {
	const char *defines_list[] = {
		"#define CUSTOM_RADIANCE_USED\n",
		"#define CUSTOM_IRRADIANCE_USED\n",
		"#define CUSTOM_RADIANCE_USED\n#define CUSTOM_IRRADIANCE_USED\n",
		"#define AMBIENT_LIGHT_DISABLED\n",
		"#define MODE_UNSHADED\n",
		"#define UBERSHADER\n",
	};
	for (const String lightmap : { "", "#define USE_LIGHTMAP\n" }) {
		for (const char *feature_defines : defines_list) {
			const String defines = "\n" + lightmap + feature_defines;
			INFO(vformat("Variant with these defines:%s", defines));
			const Vector<String> sources = build_color_pass_sources(defines);
			REQUIRE(sources.size() == RenderingDeviceCommons::SHADER_STAGE_MAX);
			for (const RenderingDeviceCommons::ShaderStage stage : { RenderingDeviceCommons::SHADER_STAGE_VERTEX, RenderingDeviceCommons::SHADER_STAGE_FRAGMENT }) {
				String error;
				CHECK_MESSAGE(compiles(stage, sources[stage], error), error);
			}
		}
	}
}

} // namespace TestSceneForwardClusteredLighting

#endif // defined(RD_ENABLED) && defined(MODULE_GLSLANG_ENABLED)
