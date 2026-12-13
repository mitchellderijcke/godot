#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

// Indirect dispatch arguments for the SSR passes after the downsample pass. The downsample pass
// sets `reflective` when any pixel may show a reflection; without one, the passes dispatch nothing.
// The last dispatch is the resolve pass's, which also runs when the previous frame had a reflective
// pixel, to write zeroes over its reflections.
layout(set = 0, binding = 0, std430) restrict buffer IndirectData {
	uint reflective;
	uint pad[3];
	uvec4 dispatches[];
}
indirect_data;

// Whether the previous frame had a reflective pixel, kept with the view's other SSR buffers.
layout(r32f, set = 0, binding = 1) uniform restrict image2D previous_reflective;

layout(push_constant, std430) uniform Params {
	uint dispatch_count;
	uint pad[3];
}
params;

void main() {
	uint index = gl_GlobalInvocationID.x;
	if (index >= params.dispatch_count) {
		return;
	}

	bool reflective = indirect_data.reflective != 0u;
	if (index == params.dispatch_count - 1u) {
		if (!reflective && imageLoad(previous_reflective, ivec2(0)).r == 0.0) {
			indirect_data.dispatches[index] = uvec4(0u);
		}
		imageStore(previous_reflective, ivec2(0), vec4(reflective ? 1.0 : 0.0));
	} else if (!reflective) {
		indirect_data.dispatches[index] = uvec4(0u);
	}
}
