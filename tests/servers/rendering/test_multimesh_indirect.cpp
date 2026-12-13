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

namespace TestMultiMeshIndirect {

// Owns a RenderingDevice without a window and the RD mesh storage on top of it.
// Both stay null when no Vulkan device is available, such as on CI runners.
struct LocalMeshStorage {
	RenderingContextDriver *context = nullptr;
	RenderingDevice *device = nullptr;
	RendererRD::MeshStorage *mesh_storage = nullptr;

	LocalMeshStorage() {
		if (RenderingDevice::get_singleton() != nullptr) {
			// The mesh storage talks to the singleton, which would not be ours.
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

RID create_triangle_mesh(RendererRD::MeshStorage *p_mesh_storage) {
	PackedVector3Array vertices;
	vertices.push_back(Vector3(0, 0, 0));
	vertices.push_back(Vector3(1, 0, 0));
	vertices.push_back(Vector3(0, 1, 0));
	PackedInt32Array indices;
	indices.push_back(0);
	indices.push_back(1);
	indices.push_back(2);

	Array arrays;
	arrays.resize(RSE::ARRAY_MAX);
	arrays[RSE::ARRAY_VERTEX] = vertices;
	arrays[RSE::ARRAY_INDEX] = indices;

	RenderingServerTypes::SurfaceData surface;
	const Error err = RenderingServer::get_singleton()->mesh_create_surface_data_from_arrays(&surface, RSE::PRIMITIVE_TRIANGLES, arrays);
	REQUIRE(err == OK);

	const RID mesh = p_mesh_storage->mesh_allocate();
	p_mesh_storage->mesh_initialize(mesh);
	p_mesh_storage->mesh_add_surface(mesh, surface);
	return mesh;
}

TEST_CASE("[MultiMesh][RenderingDevice] Reallocating and freeing an indirect MultiMesh frees its command buffer") {
	LocalMeshStorage local;
	if (local.mesh_storage == nullptr) {
		MESSAGE("Skipped: no Vulkan RenderingDevice available.");
		return;
	}
	RendererRD::MeshStorage *mesh_storage = local.mesh_storage;
	RenderingDevice *device = local.device;

	const RID mesh = create_triangle_mesh(mesh_storage);
	const RID multimesh = mesh_storage->multimesh_allocate();
	mesh_storage->multimesh_initialize(multimesh);

	// The documented order: allocate the data first, then set the mesh.
	mesh_storage->multimesh_allocate_data(multimesh, 16, RSE::MULTIMESH_TRANSFORM_3D, false, false, true);
	mesh_storage->multimesh_set_mesh(multimesh, mesh);
	const RID first = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
	REQUIRE(first.is_valid());
	CHECK(buffer_is_alive(device, first));

	SUBCASE("Changing the instance count replaces the command buffer") {
		mesh_storage->multimesh_allocate_data(multimesh, 32, RSE::MULTIMESH_TRANSFORM_3D, false, false, true);
		const RID second = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
		CHECK_FALSE(buffer_is_alive(device, first));
		CHECK(second.is_valid());
		CHECK(second != first);
		CHECK(buffer_is_alive(device, second));
		CHECK(mesh_storage->multimesh_uses_indirect(multimesh));

		mesh_storage->multimesh_free(multimesh);
		CHECK_FALSE(buffer_is_alive(device, second));
	}

	SUBCASE("Turning indirect drawing off and on again with the same data") {
		mesh_storage->multimesh_allocate_data(multimesh, 16, RSE::MULTIMESH_TRANSFORM_3D, false, false, false);
		CHECK_FALSE(mesh_storage->multimesh_uses_indirect(multimesh));
		CHECK_FALSE(mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh).is_valid());
		CHECK_FALSE(buffer_is_alive(device, first));

		mesh_storage->multimesh_allocate_data(multimesh, 16, RSE::MULTIMESH_TRANSFORM_3D, false, false, true);
		const RID second = mesh_storage->multimesh_get_command_buffer_rd_rid(multimesh);
		CHECK(mesh_storage->multimesh_uses_indirect(multimesh));
		CHECK(second.is_valid());
		CHECK(buffer_is_alive(device, second));

		mesh_storage->multimesh_free(multimesh);
		CHECK_FALSE(buffer_is_alive(device, second));
	}

	SUBCASE("Freeing the MultiMesh frees its command buffer") {
		mesh_storage->multimesh_free(multimesh);
		CHECK_FALSE(buffer_is_alive(device, first));
	}

	mesh_storage->mesh_free(mesh);
}

} // namespace TestMultiMeshIndirect

#endif // VULKAN_ENABLED
