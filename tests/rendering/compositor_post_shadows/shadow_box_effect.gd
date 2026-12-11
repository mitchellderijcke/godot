extends CompositorEffect

# Draws an axis-aligned box into every directional shadow split rendered this frame.
# The box is never drawn to the screen, so anything that shows up on screen is only its shadow.

const VERTEX_SHADER := """
#version 450

layout(push_constant, std430) uniform Params {
	mat4 clip_from_world;
	vec4 box_center;
	vec4 box_half_size;
} params;

// Two triangles per face, indexing the corners of a unit cube (bit 0 = x, bit 1 = y, bit 2 = z).
const int INDICES[36] = int[](
		0, 1, 3, 0, 3, 2,
		4, 6, 7, 4, 7, 5,
		0, 4, 5, 0, 5, 1,
		2, 3, 7, 2, 7, 6,
		0, 2, 6, 0, 6, 4,
		1, 5, 7, 1, 7, 3);

void main() {
	int corner_index = INDICES[gl_VertexIndex];
	vec3 corner = vec3(corner_index & 1, (corner_index >> 1) & 1, (corner_index >> 2) & 1) * 2.0 - 1.0;
	vec3 world_position = params.box_center.xyz + corner * params.box_half_size.xyz;
	gl_Position = params.clip_from_world * vec4(world_position, 1.0);
	// Flatten geometry between the light and the split's near plane onto that plane, like the
	// built-in shadow casters do, so it still casts instead of being clipped.
	gl_Position.z = min(gl_Position.z, 0.9999 * gl_Position.w);
}
"""

const FRAGMENT_SHADER := """
#version 450

void main() {
}
"""

var box_center := Vector3.ZERO
var box_half_size := Vector3.ONE

var _rd: RenderingDevice
var _shader := RID()
var _pipeline := RID()
var _pipeline_framebuffer_format := RenderingDevice.INVALID_FORMAT_ID


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_SHADOWS
	_rd = RenderingServer.get_rendering_device()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _shader.is_valid():
		# Freeing the shader also frees the pipeline that depends on it.
		_rd.free_rid(_shader)


func _render_callback(callback_type: int, render_data: RenderData) -> void:
	if callback_type != EFFECT_CALLBACK_TYPE_POST_SHADOWS:
		return

	var framebuffer: RID = render_data.get_directional_shadow_atlas_framebuffer()
	if not framebuffer.is_valid():
		return
	_ensure_pipeline(framebuffer)

	for light in render_data.get_directional_shadow_light_count():
		for split in render_data.get_directional_shadow_split_count(light):
			var projection: Projection = render_data.get_directional_shadow_split_projection(light, split)
			var transform: Transform3D = render_data.get_directional_shadow_split_transform(light, split)
			var rect: Rect2i = render_data.get_directional_shadow_split_rect(light, split)
			_draw_box(framebuffer, rect, projection * Projection(transform.affine_inverse()))


func _draw_box(framebuffer: RID, rect: Rect2i, clip_from_world: Projection) -> void:
	var params := PackedFloat32Array()
	for column: Vector4 in [clip_from_world.x, clip_from_world.y, clip_from_world.z, clip_from_world.w]:
		params.append_array([column.x, column.y, column.z, column.w])
	params.append_array([box_center.x, box_center.y, box_center.z, 0.0])
	params.append_array([box_half_size.x, box_half_size.y, box_half_size.z, 0.0])
	var params_bytes := params.to_byte_array()

	# DRAW_DEFAULT_ALL keeps the depth the built-in casters already wrote into the atlas.
	var draw_list := _rd.draw_list_begin(framebuffer, RenderingDevice.DRAW_DEFAULT_ALL, PackedColorArray(), 0.0, 0, Rect2(rect))
	_rd.draw_list_bind_render_pipeline(draw_list, _pipeline)
	_rd.draw_list_set_push_constant(draw_list, params_bytes, params_bytes.size())
	_rd.draw_list_draw(draw_list, false, 1, 36)
	_rd.draw_list_end()


func _ensure_pipeline(framebuffer: RID) -> void:
	var framebuffer_format := _rd.framebuffer_get_format(framebuffer)
	if _pipeline.is_valid() and framebuffer_format == _pipeline_framebuffer_format:
		return

	if not _shader.is_valid():
		var source := RDShaderSource.new()
		source.source_vertex = VERTEX_SHADER
		source.source_fragment = FRAGMENT_SHADER
		var spirv := _rd.shader_compile_spirv_from_source(source)
		assert(spirv.compile_error_vertex.is_empty(), spirv.compile_error_vertex)
		assert(spirv.compile_error_fragment.is_empty(), spirv.compile_error_fragment)
		_shader = _rd.shader_create_from_spirv(spirv)

	if _pipeline.is_valid():
		_rd.free_rid(_pipeline)

	# Godot renders shadows with reversed Z: larger depth values are closer to the light.
	var depth_state := RDPipelineDepthStencilState.new()
	depth_state.enable_depth_test = true
	depth_state.enable_depth_write = true
	depth_state.depth_compare_operator = RenderingDevice.COMPARE_OP_GREATER_OR_EQUAL

	_pipeline = _rd.render_pipeline_create(
			_shader,
			framebuffer_format,
			RenderingDevice.INVALID_FORMAT_ID,
			RenderingDevice.RENDER_PRIMITIVE_TRIANGLES,
			RDPipelineRasterizationState.new(),
			RDPipelineMultisampleState.new(),
			depth_state,
			RDPipelineColorBlendState.new())
	_pipeline_framebuffer_format = framebuffer_format
