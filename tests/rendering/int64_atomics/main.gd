extends Node

# Checks that compute shaders can use 64-bit integer atomics on storage buffers and storage images.
#
# Many invocations race to write to a few slots with atomicMax(). Each invocation packs a pseudo-random
# depth in the upper 32 bits and its own ID in the lower 32 bits, so each slot must end up holding the
# largest depth that was written to it together with the ID of the invocation that wrote it, exactly
# as computed on the CPU. The depths use all 32 bits, so the values must compare as unsigned 64-bit
# integers, and every depth is written twice to each slot, so the IDs must break the ties.
#
# Each check is skipped, and reported as such, when the device does not support it.
#
# Run from the repository root with a rendering device (not --headless):
#   bin/godot.linuxbsd.editor.x86_64 --path tests/rendering/int64_atomics
# The exit code is 0 when every supported check passes and 1 otherwise.

const GROUP_SIZE := 64
const INVOCATION_COUNT := GROUP_SIZE * 1024
# The image test lays out the slots as a square.
const SLOT_SIDE := 8
const SLOT_COUNT := SLOT_SIDE * SLOT_SIDE

const SHADER_HEADER := """
#version 450
#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require
%s

#define SLOT_SIDE %d
#define SLOT_COUNT %d

layout(local_size_x = %d) in;

%s

uint64_t packed_value(uint id) {
	uint depth = (id / (2 * SLOT_COUNT)) * 2654435761u;
	return (uint64_t(depth) << 32) | uint64_t(id);
}

void main() {
	uint id = gl_GlobalInvocationID.x;
	uint slot = id %% SLOT_COUNT;
	%s
}
"""

const BUFFER_EXTENSION := "#extension GL_EXT_shader_atomic_int64 : require"
const BUFFER_DECLARATION := """
layout(set = 0, binding = 0, std430) restrict buffer Nearest {
	uint64_t values[];
} nearest;
"""
const BUFFER_WRITE := "atomicMax(nearest.values[slot], packed_value(id));"

const IMAGE_EXTENSION := "#extension GL_EXT_shader_image_int64 : require"
const IMAGE_DECLARATION := "layout(set = 0, binding = 0, r64ui) uniform restrict u64image2D nearest;"
const IMAGE_WRITE := "imageAtomicMax(nearest, ivec2(slot % SLOT_SIDE, slot / SLOT_SIDE), packed_value(id));"

const IMAGE_USAGE := (
	RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	| RenderingDevice.TEXTURE_USAGE_STORAGE_ATOMIC_BIT
	| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
)

var _failures := 0
var _rd: RenderingDevice


func _ready() -> void:
	_rd = RenderingServer.create_local_rendering_device()
	if _rd == null:
		print("SKIPPED: no rendering device (run without --headless, with a Vulkan, D3D12 or Metal driver)")
		get_tree().quit(0)
		return

	print("Device: %s (%s)" % [_rd.get_device_name(), RenderingServer.get_current_rendering_driver_name()])
	if _rd.has_feature(RenderingDevice.SUPPORTS_BUFFER_INT64_ATOMICS):
		_check_slots("buffer", _run_buffer())
	else:
		print("SKIPPED buffer: SUPPORTS_BUFFER_INT64_ATOMICS is not supported")

	if not _rd.has_feature(RenderingDevice.SUPPORTS_IMAGE_INT64_ATOMICS):
		print("SKIPPED image: SUPPORTS_IMAGE_INT64_ATOMICS is not supported")
	elif not _rd.texture_is_format_supported_for_usage(RenderingDevice.DATA_FORMAT_R64_UINT, IMAGE_USAGE):
		print("SKIPPED image: DATA_FORMAT_R64_UINT does not support atomic storage")
	else:
		_check_slots("image", _run_image())

	_rd.free()
	print("FAILED: %d check(s)" % _failures if _failures > 0 else "PASSED")
	get_tree().quit(1 if _failures > 0 else 0)


# Returns the slots of a storage buffer after the dispatch.
func _run_buffer() -> PackedByteArray:
	var zeros := PackedByteArray()
	zeros.resize(SLOT_COUNT * 8)
	var buffer := _rd.storage_buffer_create(zeros.size(), zeros)
	if not _check(buffer.is_valid(), "buffer: the storage buffer must be created"):
		return PackedByteArray()
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	uniform.binding = 0
	uniform.add_id(buffer)

	var source := SHADER_HEADER % [BUFFER_EXTENSION, SLOT_SIDE, SLOT_COUNT, GROUP_SIZE, BUFFER_DECLARATION, BUFFER_WRITE]
	if not _dispatch("buffer", source, uniform):
		_rd.free_rid(buffer)
		return PackedByteArray()
	var data := _rd.buffer_get_data(buffer)
	_rd.free_rid(buffer)
	return data


# Returns the slots of a storage image after the dispatch.
func _run_image() -> PackedByteArray:
	var format := RDTextureFormat.new()
	format.format = RenderingDevice.DATA_FORMAT_R64_UINT
	format.width = SLOT_SIDE
	format.height = SLOT_SIDE
	format.usage_bits = IMAGE_USAGE
	var zeros := PackedByteArray()
	zeros.resize(SLOT_COUNT * 8)
	var image := _rd.texture_create(format, RDTextureView.new(), [zeros])
	if not _check(image.is_valid(), "image: the storage image must be created"):
		return PackedByteArray()
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	uniform.binding = 0
	uniform.add_id(image)

	var source := SHADER_HEADER % [IMAGE_EXTENSION, SLOT_SIDE, SLOT_COUNT, GROUP_SIZE, IMAGE_DECLARATION, IMAGE_WRITE]
	if not _dispatch("image", source, uniform):
		_rd.free_rid(image)
		return PackedByteArray()
	var data := _rd.texture_get_data(image, 0)
	_rd.free_rid(image)
	return data


# Compiles the compute shader through RDShaderSource and runs every invocation once.
func _dispatch(test: String, source: String, uniform: RDUniform) -> bool:
	var shader_source := RDShaderSource.new()
	shader_source.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	shader_source.source_compute = source
	var spirv := _rd.shader_compile_spirv_from_source(shader_source)
	if not _check(spirv.compile_error_compute.is_empty(), "%s: the shader must compile:\n%s" % [test, spirv.compile_error_compute]):
		return false
	var shader := _rd.shader_create_from_spirv(spirv)
	if not _check(shader.is_valid(), "%s: the shader must be created" % test):
		return false

	var pipeline := _rd.compute_pipeline_create(shader)
	var uniform_set := _rd.uniform_set_create([uniform], shader, 0)
	if not _check(pipeline.is_valid() and uniform_set.is_valid(), "%s: the pipeline and the uniform set must be created" % test):
		# Frees the pipeline and the uniform set with it.
		_rd.free_rid(shader)
		return false
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, pipeline)
	_rd.compute_list_bind_uniform_set(list, uniform_set, 0)
	_rd.compute_list_dispatch(list, INVOCATION_COUNT / GROUP_SIZE, 1, 1)
	_rd.compute_list_end()
	_rd.submit()
	_rd.sync()
	# Frees the pipeline and the uniform set with it.
	_rd.free_rid(shader)
	return true


func _check_slots(test: String, data: PackedByteArray) -> void:
	if data.is_empty():
		return
	if not _check(data.size() == SLOT_COUNT * 8, "%s: expected %d bytes, got %d" % [test, SLOT_COUNT * 8, data.size()]):
		return
	var expected_depths := PackedInt64Array()
	var expected_ids := PackedInt64Array()
	_expected_slots(expected_depths, expected_ids)
	var wrong := 0
	for slot in SLOT_COUNT:
		# The values are little-endian; reading the halves apart keeps them unsigned.
		var id := data.decode_u32(slot * 8)
		var depth := data.decode_u32(slot * 8 + 4)
		if depth != expected_depths[slot] or id != expected_ids[slot]:
			wrong += 1
			if wrong <= 4:
				printerr("%s: slot %d holds depth 0x%08x and ID %d, expected depth 0x%08x and ID %d" % [test, slot, depth, id, expected_depths[slot], expected_ids[slot]])
	if _check(wrong == 0, "%s: %d of %d slots hold the wrong value" % [test, wrong, SLOT_COUNT]):
		print("PASSED %s: %d invocations resolved into %d slots" % [test, INVOCATION_COUNT, SLOT_COUNT])


# The depth and ID of the largest packed value written to each slot, as the shader computes them.
static func _expected_slots(r_depths: PackedInt64Array, r_ids: PackedInt64Array) -> void:
	r_depths.resize(SLOT_COUNT)
	r_depths.fill(-1)
	r_ids.resize(SLOT_COUNT)
	r_ids.fill(-1)
	for id in INVOCATION_COUNT:
		@warning_ignore("integer_division")
		var depth := ((id / (2 * SLOT_COUNT)) * 2654435761) & 0xFFFFFFFF
		var slot := id % SLOT_COUNT
		if depth > r_depths[slot] or (depth == r_depths[slot] and id > r_ids[slot]):
			r_depths[slot] = depth
			r_ids[slot] = id


func _check(condition: bool, description: String) -> bool:
	if not condition:
		_failures += 1
		printerr("FAIL: " + description)
	return condition
