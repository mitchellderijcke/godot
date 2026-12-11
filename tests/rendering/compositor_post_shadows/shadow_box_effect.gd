extends CompositorEffect

# Draws axis-aligned boxes into every directional shadow split rendered this frame. The boxes are never
# drawn to the screen, so anything that shows up on screen is only their shadow.
# Every callback also records what RenderData reported, so the test can check the API values; with any
# callback type other than EFFECT_CALLBACK_TYPE_POST_SHADOWS the effect only records.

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
	// built-in shadow casters do with pancaking, so it still casts instead of being clipped.
	gl_Position.z = min(gl_Position.z, 0.9999 * gl_Position.w);
}
"""

const FRAGMENT_SHADER := """
#version 450

void main() {
}
"""

# The boxes to draw, as AABBs in world space.
var boxes: Array[AABB] = []

var _rd: RenderingDevice
var _shader := RID()
var _pipeline := RID()
var _pipeline_framebuffer_format := RenderingDevice.INVALID_FORMAT_ID

var _mutex := Mutex.new()
var _report := {}


func _init(callback_type := EFFECT_CALLBACK_TYPE_POST_SHADOWS) -> void:
	effect_callback_type = callback_type
	_rd = RenderingServer.get_rendering_device()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _shader.is_valid():
		# Rendering device resources must be freed on the render thread. Freeing the shader also frees
		# the pipeline that depends on it.
		RenderingServer.call_on_render_thread(_rd.free_rid.bind(_shader))
		_shader = RID()


# Returns what RenderData reported during the last callback:
# { atlas_texture: RID, atlas_texture_exists: bool, lights: [{ light: RID, splits: [Rect2i] }] }.
func get_report() -> Dictionary:
	_mutex.lock()
	var report := _report.duplicate(true)
	_mutex.unlock()
	return report


func _render_callback(callback_type: int, render_data: RenderData) -> void:
	_record(render_data)
	if callback_type != EFFECT_CALLBACK_TYPE_POST_SHADOWS:
		return
	if render_data.get_directional_shadow_light_count() == 0:
		return

	var atlas_texture: RID = render_data.get_directional_shadow_atlas_texture()
	# The cache returns the same framebuffer for the same texture, and frees it when the texture is freed,
	# for example when the atlas is resized.
	var framebuffer := FramebufferCacheRD.get_cache_multipass([atlas_texture], [], 1)
	_ensure_pipeline(framebuffer)

	for light in render_data.get_directional_shadow_light_count():
		for split in render_data.get_directional_shadow_split_count(light):
			var projection: Projection = render_data.get_directional_shadow_split_projection(light, split)
			var transform: Transform3D = render_data.get_directional_shadow_split_transform(light, split)
			var rect: Rect2i = render_data.get_directional_shadow_split_rect(light, split)
			var clip_from_world := projection * Projection(transform.affine_inverse())
			for box in boxes:
				_draw_box(framebuffer, rect, clip_from_world, box)


func _record(render_data: RenderData) -> void:
	var atlas_texture: RID = render_data.get_directional_shadow_atlas_texture()
	var lights := []
	for light in render_data.get_directional_shadow_light_count():
		var splits := []
		for split in render_data.get_directional_shadow_split_count(light):
			splits.append(render_data.get_directional_shadow_split_rect(light, split))
		lights.append({ light = render_data.get_directional_shadow_light(light), splits = splits })

	_mutex.lock()
	_report = {
		atlas_texture = atlas_texture,
		atlas_texture_exists = atlas_texture.is_valid() and _rd.texture_is_valid(atlas_texture),
		lights = lights,
	}
	_mutex.unlock()


func _draw_box(framebuffer: RID, rect: Rect2i, clip_from_world: Projection, box: AABB) -> void:
	var params := PackedFloat32Array()
	for column: Vector4 in [clip_from_world.x, clip_from_world.y, clip_from_world.z, clip_from_world.w]:
		params.append_array([column.x, column.y, column.z, column.w])
	var center := box.get_center()
	var half_size := box.size * 0.5
	params.append_array([center.x, center.y, center.z, 0.0])
	params.append_array([half_size.x, half_size.y, half_size.z, 0.0])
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

	# Godot renders shadows with reversed Z: larger depth values are closer to the light. Culling is left
	# disabled; directional shadow projections do not flip Y, which reverses the winding compared to the
	# camera's projection.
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
