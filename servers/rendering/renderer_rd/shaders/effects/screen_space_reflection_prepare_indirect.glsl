#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

// Indirect dispatch arguments for the SSR passes after the downsample pass. The downsample pass
// sets `reflective` when any pixel may show a reflection; without one, the passes dispatch nothing.
layout(set = 0, binding = 0, std430) restrict buffer IndirectData {
	uint reflective;
	uint pad[3];
	uvec4 dispatches[];
}
indirect_data;

layout(push_constant, std430) uniform Params {
	uint dispatch_count;
	uint pad[3];
}
params;

void main() {
	uint index = gl_GlobalInvocationID.x;
	if (index < params.dispatch_count && indirect_data.reflective == 0u) {
		indirect_data.dispatches[index] = uvec4(0u);
	}
}
