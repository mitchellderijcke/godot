#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D source_depth;
layout(set = 0, binding = 1) uniform sampler2D source_normal_roughness;
layout(r32f, set = 0, binding = 2) uniform restrict writeonly image2D dest_depth;
layout(rgba8, set = 0, binding = 3) uniform restrict writeonly image2D dest_normal_roughness;

// Set when any pixel may show a reflection, so the later SSR passes run (see screen_space_reflection_prepare_indirect.glsl).
layout(set = 0, binding = 4, std430) restrict buffer IndirectData {
	uint reflective;
}
indirect_data;

layout(push_constant, std430) uniform Params {
	ivec2 screen_size;
	ivec2 pad;
}
params;

shared uint group_reflective;

// Whether the scene shader may show a reflection on this pixel: it is not the sky, and its roughness is
// below the scene shader's 0.7 cutoff. Roughness is stored in steps of 1 / 127: 89 / 127 still holds
// materials just under 0.7. Must match the resolve pass, which skips every other pixel.
bool is_reflective(ivec2 sample_pos, float sample_depth) {
	if (sample_depth == 0.0) {
		return false;
	}
	float roughness = texelFetch(source_normal_roughness, sample_pos, 0).w;
	if (roughness > 0.5) {
		roughness = 1.0 - roughness;
	}
	return roughness / (127.0 / 255.0) < 0.705;
}

void get_sample(ivec2 sample_pos, inout float depth, inout ivec2 winner_sample_pos, inout bool reflective) {
	float sample_depth = texelFetch(source_depth, sample_pos, 0).x;
	reflective = reflective || is_reflective(sample_pos, sample_depth);

	if (depth < sample_depth) {
		depth = sample_depth;
		winner_sample_pos = sample_pos;
	}
}

void main() {
	ivec2 pixel_pos = ivec2(gl_GlobalInvocationID.xy);

	if (gl_LocalInvocationIndex == 0) {
		group_reflective = 0u;
	}
	memoryBarrierShared();
	barrier();

	if (all(lessThan(pixel_pos, params.screen_size))) {
		ivec2 sample_pos = pixel_pos * 2 + ivec2(0, 0);
		float depth = texelFetch(source_depth, sample_pos, 0).x;
		bool reflective = is_reflective(sample_pos, depth);

		get_sample(pixel_pos * 2 + ivec2(1, 0), depth, sample_pos, reflective);
		get_sample(pixel_pos * 2 + ivec2(0, 1), depth, sample_pos, reflective);
		get_sample(pixel_pos * 2 + ivec2(1, 1), depth, sample_pos, reflective);

#ifdef MODE_ODD_WIDTH
		get_sample(pixel_pos * 2 + ivec2(2, 0), depth, sample_pos, reflective);
		get_sample(pixel_pos * 2 + ivec2(2, 1), depth, sample_pos, reflective);
#endif

#ifdef MODE_ODD_HEIGHT
		get_sample(pixel_pos * 2 + ivec2(0, 2), depth, sample_pos, reflective);
		get_sample(pixel_pos * 2 + ivec2(1, 2), depth, sample_pos, reflective);
#endif

#if defined(MODE_ODD_WIDTH) && defined(MODE_ODD_HEIGHT)
		get_sample(pixel_pos * 2 + ivec2(2, 2), depth, sample_pos, reflective);
#endif

		imageStore(dest_depth, pixel_pos, vec4(depth, 0.0, 0.0, 0.0));
		imageStore(dest_normal_roughness, pixel_pos, texelFetch(source_normal_roughness, sample_pos, 0));

		if (reflective) {
			atomicOr(group_reflective, 1u);
		}
	}

	memoryBarrierShared();
	barrier();
	if (gl_LocalInvocationIndex == 0 && group_reflective != 0u) {
		atomicOr(indirect_data.reflective, 1u);
	}
}
