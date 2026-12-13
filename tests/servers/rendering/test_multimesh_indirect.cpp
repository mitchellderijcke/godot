/**************************************************************************/
/*  test_multimesh_indirect.cpp                                           */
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

TEST_FORCE_LINK(test_multimesh_indirect)

#if defined(VULKAN_ENABLED)

#include "drivers/vulkan/rendering_context_driver_vulkan.h"
#include "servers/rendering/renderer_rd/storage_rd/mesh_storage.h"
#include "servers/rendering/rendering_device.h"
#include "servers/rendering/rendering_server.h"
#include "tests/test_tools.h"

#if defined(LINUXBSD_ENABLED) && (defined(ASAN_ENABLED) || defined(LSAN_ENABLED))
#include <dlfcn.h>
#endif

namespace TestMultiMeshIndirect {

// Some Vulkan drivers keep allocations for the lifetime of the process in their static data, such as the
// L3 cache topology Mesa's lavapipe detects on some processors. The Vulkan loader unloads the driver together with
// the instance, after which LeakSanitizer reports those allocations as leaks, once for every device these
// tests create. In sanitizer builds, keeping the driver loaded until the process exits leaves them reachable.
void keep_driver_loaded(RenderingDevice *p_device) {
#if defined(LINUXBSD_ENABLED) && (defined(ASAN_ENABLED) || defined(LSAN_ENABLED))
	VkDevice vk_device = reinterpret_cast<VkDevice>(static_cast<uintptr_t>(p_device->get_driver_resource(RenderingDevice::DRIVER_RESOURCE_LOGICAL_DEVICE)));
	if (vk_device == VK_NULL_HANDLE) {
		return;
	}
	// The loader hands out device functions straight from the driver, apart from a few it wraps itself. A device
	// layer that intercepts this function, such as the validation layer, would be found instead of the driver.
	PFN_vkVoidFunction driver_function = vkGetDeviceProcAddr(vk_device, "vkQueueWaitIdle");
	Dl_info info;
	if (driver_function == nullptr || dladdr(reinterpret_cast<void *>(driver_function), &info) == 0 || info.dli_fname == nullptr) {
		return;
	}
	// RTLD_NODELETE marks the already loaded driver as never unloaded; the handle itself is not needed.
	void *handle = dlopen(info.dli_fname, RTLD_NOW | RTLD_NOLOAD | RTLD_NODELETE);
	if (handle != nullptr) {
		dlclose(handle);
	}
#endif
}

// Owns a RenderingDevice without a window and the RD mesh storage on top of it.
// Both stay null when no Vulkan device is available. CI runners with a software Vulkan driver, such as
// lavapipe, do have one, so these tests run there.
struct LocalMeshStorage {
	RenderingContextDriver *context = nullptr;
	RenderingDevice *device = nullptr;
	RendererRD::MeshStorage *mesh_storage = nullptr;

	LocalMeshStorage() {
		if (RenderingDevice::get_singleton() != nullptr || RendererRD::MeshStorage::get_singleton() != nullptr) {
			// The mesh storage is a singleton and talks to the RenderingDevice singleton, which would not be ours.
			return;
		}

		context = memnew(RenderingContextDriverVulkan);
		ERR_PRINT_OFF;
		Error err = context->initialize();
		ERR_PRINT_ON;
		if (err != OK) {
			memdelete(context);
			context = nullptr;
			return;
		}

		device = memnew(RenderingDevice);
		ERR_PRINT_OFF;
		err = device->initialize(context);
		ERR_PRINT_ON;
		if (err != OK) {
			memdelete(device);
			device = nullptr;
			memdelete(context);
			context = nullptr;
			return;
		}

		keep_driver_loaded(device);
		mesh_storage = memnew(RendererRD::MeshStorage);
	}

	~LocalMeshStorage() {
		if (mesh_storage) {
			memdelete(mesh_storage);
		}
		if (device) {
			memdelete(device);
		}
		if (context) {
			memdelete(context);
		}
	}
};

bool buffer_is_alive(RenderingDevice *p_device, RID p_buffer) {
	ERR_PRINT_OFF;
	const uint64_t driver_id = p_device->get_driver_resource(RenderingDevice::DRIVER_RESOURCE_BUFFER, p_buffer);
	ERR_PRINT_ON;
	return driver_id != 0;
}

Vector<uint32_t> read_commands(RenderingDevice *p_device, RID p_buffer) {
	const Vector<uint8_t> data = p_device->buffer_get_data(p_buffer);
	Vector<uint32_t> commands;
	commands.resize(data.size() / sizeof(uint32_t));
	memcpy(commands.ptrw(), data.ptr(), commands.size() * sizeof(uint32_t));
	return commands;
}

// One indirect draw command per surface: the vertex or index count, the instance count, then three zeroes.
Vector<uint32_t> expected_commands(std::initializer_list<uint32_t> p_drawn_counts, uint32_t p_instance_count) {
	Vector<uint32_t> commands;
	for (const uint32_t drawn_count : p_drawn_counts) {
		commands.push_back(drawn_count);
		commands.push_back(p_instance_count);
		commands.push_back(0);
		commands.push_back(0);
		commands.push_back(0);
	}
	return commands;
}

void add_surface(RendererRD::MeshStorage *p_mesh_storage, RID p_mesh, const PackedVector3Array &p_vertices, const PackedInt32Array &p_indices) {
	Array arrays;
	arrays.resize(RSE::ARRAY_MAX);
	arrays[RSE::ARRAY_VERTEX] = p_vertices;
	if (!p_indices.is_empty()) {
		arrays[RSE::ARRAY_INDEX] = p_indices;
	}

	RenderingServerTypes::SurfaceData surface;
	const Error err = RenderingServer::get_singleton()->mesh_create_surface_data_from_arrays(&surface, RSE::PRIMITIVE_TRIANGLES, arrays);
	REQUIRE(err == OK);
	p_mesh_storage->mesh_add_surface(p_mesh, surface);
}

RID create_mesh(RendererRD::MeshStorage *p_mesh_storage) {
	const RID mesh = p_mesh_storage->mesh_allocate();
	p_mesh_storage->mesh_initialize(mesh);
	return mesh;
}

// An indexed quad: 4 vertices drawn with 6 indices.
void add_quad(RendererRD::MeshStorage *p_mesh_storage, RID p_mesh) {
	add_surface(p_mesh_storage, p_mesh, { Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(1, 1, 0), Vector3(0, 1, 0) }, { 0, 1, 2, 0, 2, 3 });
}

// A triangle without indices: 3 vertices.
void add_triangle(RendererRD::MeshStorage *p_mesh_storage, RID p_mesh) {
	add_surface(p_mesh_storage, p_mesh, { Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0) }, PackedInt32Array());
}

TEST_CASE("[MultiMesh][RenderingDevice] The command buffer of an indirect MultiMesh follows its data and mesh") {
	LocalMeshStorage local;
	if (local.mesh_storage == nullptr) {
		MESSAGE("Skipped: no Vulkan RenderingDevice available.");
		return;
	}
	RendererRD::MeshStorage *mesh_storage = local.mesh_storage;
	RenderingDevice *device = local.device;

	const RID quad_and_triangle = create_mesh(mesh_storage);
	add_quad(mesh_storage, quad_and_triangle);
	add_triangle(mesh_storage, quad_and_triangle);
	const RID quad = create_mesh(mesh_storage);
	add_quad(mesh_storage, quad);
	const RID empty = create_mesh(mesh_storage);

	const RID multimesh = mesh_storage->multimesh_allocate();
	mesh_storage->multimesh_initialize(multimesh);

	// The documented order: allocate the data first, then set the mesh.
	mesh_storage->multimesh_allocate_data(multimesh, 16, RSE::MULTIMESH_TRANSFORM_3D, false, false, true);
	mesh_storage->multimesh_set_mesh(multimesh, quad_and_triangle);
	const RID first = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
	REQUIRE(first.is_valid());
	CHECK(buffer_is_alive(device, first));
	CHECK(read_commands(device, first) == expected_commands({ 6, 3 }, 0));

	SUBCASE("Reallocating replaces the command buffer and keeps the visible instance count") {
		mesh_storage->multimesh_set_visible_instances(multimesh, 10);
		CHECK(read_commands(device, first) == expected_commands({ 6, 3 }, 10));

		mesh_storage->multimesh_allocate_data(multimesh, 32, RSE::MULTIMESH_TRANSFORM_3D, false, false, true);
		const RID second = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
		CHECK_FALSE(buffer_is_alive(device, first));
		REQUIRE(second.is_valid());
		CHECK(second != first);
		CHECK(buffer_is_alive(device, second));
		CHECK(mesh_storage->multimesh_uses_indirect(multimesh));
		CHECK(read_commands(device, second) == expected_commands({ 6, 3 }, 10));

		// Shrinking clamps the visible instance count.
		mesh_storage->multimesh_allocate_data(multimesh, 8, RSE::MULTIMESH_TRANSFORM_3D, false, false, true);
		const RID third = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
		CHECK_FALSE(buffer_is_alive(device, second));
		REQUIRE(third.is_valid());
		CHECK(mesh_storage->multimesh_get_visible_instances(multimesh) == 8);
		CHECK(read_commands(device, third) == expected_commands({ 6, 3 }, 8));

		mesh_storage->multimesh_set_visible_instances(multimesh, 5);
		CHECK(read_commands(device, third) == expected_commands({ 6, 3 }, 5));

		mesh_storage->multimesh_free(multimesh);
		CHECK_FALSE(buffer_is_alive(device, third));
	}

	SUBCASE("Turning indirect drawing off and on again with the same data") {
		mesh_storage->multimesh_set_visible_instances(multimesh, 10);

		mesh_storage->multimesh_allocate_data(multimesh, 16, RSE::MULTIMESH_TRANSFORM_3D, false, false, false);
		CHECK_FALSE(mesh_storage->multimesh_uses_indirect(multimesh));
		CHECK_FALSE(mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh).is_valid());
		CHECK_FALSE(buffer_is_alive(device, first));

		mesh_storage->multimesh_allocate_data(multimesh, 16, RSE::MULTIMESH_TRANSFORM_3D, false, false, true);
		const RID second = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
		CHECK(mesh_storage->multimesh_uses_indirect(multimesh));
		REQUIRE(second.is_valid());
		CHECK(buffer_is_alive(device, second));
		CHECK(read_commands(device, second) == expected_commands({ 6, 3 }, 10));

		mesh_storage->multimesh_free(multimesh);
		CHECK_FALSE(buffer_is_alive(device, second));
	}

	SUBCASE("Changing and clearing the mesh") {
		mesh_storage->multimesh_set_mesh(multimesh, quad);
		const RID second = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
		CHECK_FALSE(buffer_is_alive(device, first));
		REQUIRE(second.is_valid());
		CHECK(read_commands(device, second) == expected_commands({ 6 }, 0));

		mesh_storage->multimesh_set_mesh(multimesh, empty);
		CHECK_FALSE(buffer_is_alive(device, second));
		CHECK_FALSE(mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh).is_valid());

		mesh_storage->multimesh_set_mesh(multimesh, quad);
		const RID third = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
		REQUIRE(third.is_valid());

		ErrorDetector error_detector;
		mesh_storage->multimesh_set_mesh(multimesh, RID());
		CHECK_FALSE(error_detector.has_error);
		CHECK_FALSE(buffer_is_alive(device, third));
		CHECK_FALSE(mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh).is_valid());

		mesh_storage->multimesh_free(multimesh);
	}

	SUBCASE("Freeing the MultiMesh frees its command buffer") {
		mesh_storage->multimesh_free(multimesh);
		CHECK_FALSE(buffer_is_alive(device, first));
	}

	mesh_storage->mesh_free(empty);
	mesh_storage->mesh_free(quad);
	mesh_storage->mesh_free(quad_and_triangle);
}

TEST_CASE("[MultiMesh][RenderingDevice] An indirect MultiMesh gets a command buffer when its mesh is set before its data") {
	LocalMeshStorage local;
	if (local.mesh_storage == nullptr) {
		MESSAGE("Skipped: no Vulkan RenderingDevice available.");
		return;
	}
	RendererRD::MeshStorage *mesh_storage = local.mesh_storage;
	RenderingDevice *device = local.device;

	const RID quad = create_mesh(mesh_storage);
	add_quad(mesh_storage, quad);

	const RID multimesh = mesh_storage->multimesh_allocate();
	mesh_storage->multimesh_initialize(multimesh);
	mesh_storage->multimesh_set_mesh(multimesh, quad);
	CHECK_FALSE(mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh).is_valid());

	// The same data that freeing the MultiMesh reallocates it with, apart from the indirect flag.
	mesh_storage->multimesh_allocate_data(multimesh, 0, RSE::MULTIMESH_TRANSFORM_2D, false, false, true);
	const RID command_buffer = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
	REQUIRE(command_buffer.is_valid());
	CHECK(read_commands(device, command_buffer) == expected_commands({ 6 }, 0));

	mesh_storage->multimesh_free(multimesh);
	CHECK_FALSE(buffer_is_alive(device, command_buffer));

	mesh_storage->mesh_free(quad);
}

} // namespace TestMultiMeshIndirect

#endif // VULKAN_ENABLED
