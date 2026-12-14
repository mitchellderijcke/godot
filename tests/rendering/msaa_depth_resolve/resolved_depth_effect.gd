extends CompositorEffect

# A compositor effect that asks for the resolved depth.
# As a no-op, it makes the renderer resolve depth at its callback point without changing the image.
# With show_depth, it also blends a stripe pattern of the resolved depth into the color, so a stale
# resolved depth shows in the image.

const SHADER := """
#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(set = 0, binding = 0) uniform sampler2D depth_tex;
layout(rgba16f, set = 0, binding = 1) uniform image2D color_img;
layout(push_constant, std430) uniform Params {
	vec2 size;
	vec2 pad;
} params;
void main() {
	ivec2 p = ivec2(gl_GlobalInvocationID.xy);
	if (p.x >= int(params.size.x) || p.y >= int(params.size.y)) {
		return;
	}
	float d = texelFetch(depth_tex, p, 0).r;
	vec4 c = imageLoad(color_img, p);
	c.rgb = mix(c.rgb, vec3(fract(d * 40.0)), 0.5);
	imageStore(color_img, p, c);
}
"""

var _show_depth := false
var _rd: RenderingDevice
var _shader := RID()
var _pipeline := RID()
var _sampler := RID()


func _init(callback_type: int, show_depth: bool) -> void:
	effect_callback_type = callback_type
	access_resolved_depth = true
	access_resolved_color = show_depth
	_show_depth = show_depth
	_rd = RenderingServer.get_rendering_device()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _shader.is_valid():
		_rd.free_rid(_sampler)
		_rd.free_rid(_shader) # Also frees the pipeline.


func _render_callback(_callback_type: int, render_data: RenderData) -> void:
	if not _show_depth:
		return
	if not _shader.is_valid():
		var source := RDShaderSource.new()
		source.source_compute = SHADER
		var spirv := _rd.shader_compile_spirv_from_source(source)
		if not spirv.compile_error_compute.is_empty():
			push_error(spirv.compile_error_compute)
			return
		_shader = _rd.shader_create_from_spirv(spirv)
		_pipeline = _rd.compute_pipeline_create(_shader)
		_sampler = _rd.sampler_create(RDSamplerState.new())
	var buffers: RenderSceneBuffersRD = render_data.get_render_scene_buffers()
	var size := buffers.get_internal_size()
	for view in buffers.get_view_count():
		var depth_uniform := RDUniform.new()
		depth_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		depth_uniform.binding = 0
		depth_uniform.add_id(_sampler)
		depth_uniform.add_id(buffers.get_depth_layer(view, false))
		var color_uniform := RDUniform.new()
		color_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		color_uniform.binding = 1
		color_uniform.add_id(buffers.get_color_layer(view, false))
		var uniform_set := UniformSetCacheRD.get_cache(_shader, 0, [depth_uniform, color_uniform])
		var push_constant := PackedFloat32Array([size.x, size.y, 0, 0]).to_byte_array()
		var compute_list := _rd.compute_list_begin()
		_rd.compute_list_bind_compute_pipeline(compute_list, _pipeline)
		_rd.compute_list_bind_uniform_set(compute_list, uniform_set, 0)
		_rd.compute_list_set_push_constant(compute_list, push_constant, push_constant.size())
		_rd.compute_list_dispatch(compute_list, (size.x + 7) / 8, (size.y + 7) / 8, 1)
		_rd.compute_list_end()
