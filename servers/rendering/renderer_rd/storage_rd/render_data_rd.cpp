/**************************************************************************/
/*  render_data_rd.cpp                                                    */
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

#include "render_data_rd.h"

#include "servers/rendering/renderer_rd/storage_rd/light_storage.h"

// `directional_shadows` lists the entries of `render_shadows` rendered into the directional shadow atlas
// this frame: one per split, grouped by light, with each light's splits in order. It is only filled while
// rendering, so on a frame (or a RenderDataRD) without directional shadows every getter returns an empty
// value without touching the light storage.

bool RenderDataRD::_find_directional_shadow_light(int p_light, uint32_t &r_first, int &r_split_count) const {
	int light = -1;
	RID light_instance;
	for (uint32_t i = 0; i < directional_shadows.size(); i++) {
		const RID current_light_instance = render_shadows[directional_shadows[i]].light;
		if (current_light_instance != light_instance) {
			if (light == p_light) {
				break; // All splits of the requested light have been counted.
			}
			light++;
			light_instance = current_light_instance;
			r_first = i;
			r_split_count = 0;
		}
		r_split_count++;
	}
	return p_light >= 0 && light == p_light;
}

int RenderDataRD::_get_directional_shadow_index(int p_light, int p_split) const {
	uint32_t first = 0;
	int split_count = 0;
	ERR_FAIL_COND_V_MSG(!_find_directional_shadow_light(p_light, first, split_count), -1, vformat("Index p_light = %d is out of bounds (get_directional_shadow_light_count() = %d).", p_light, get_directional_shadow_light_count()));
	ERR_FAIL_INDEX_V(p_split, split_count, -1);
	return directional_shadows[first + p_split];
}

RID RenderDataRD::get_directional_shadow_atlas_texture() const {
	if (directional_shadows.is_empty()) {
		return RID();
	}
	return RendererRD::LightStorage::get_singleton()->directional_shadow_get_texture();
}

int RenderDataRD::get_directional_shadow_light_count() const {
	int count = 0;
	RID previous_light_instance;
	for (const int index : directional_shadows) {
		if (render_shadows[index].light != previous_light_instance) {
			count++;
			previous_light_instance = render_shadows[index].light;
		}
	}
	return count;
}

RID RenderDataRD::get_directional_shadow_light(int p_light) const {
	uint32_t first = 0;
	int split_count = 0;
	ERR_FAIL_COND_V_MSG(!_find_directional_shadow_light(p_light, first, split_count), RID(), vformat("Index p_light = %d is out of bounds (get_directional_shadow_light_count() = %d).", p_light, get_directional_shadow_light_count()));
	return RendererRD::LightStorage::get_singleton()->light_instance_get_base_light(render_shadows[directional_shadows[first]].light);
}

int RenderDataRD::get_directional_shadow_split_count(int p_light) const {
	uint32_t first = 0;
	int split_count = 0;
	ERR_FAIL_COND_V_MSG(!_find_directional_shadow_light(p_light, first, split_count), 0, vformat("Index p_light = %d is out of bounds (get_directional_shadow_light_count() = %d).", p_light, get_directional_shadow_light_count()));
	return split_count;
}

Rect2i RenderDataRD::get_directional_shadow_split_rect(int p_light, int p_split) const {
	const int index = _get_directional_shadow_index(p_light, p_split);
	if (index < 0) {
		return Rect2i();
	}
	RendererRD::LightStorage *light_storage = RendererRD::LightStorage::get_singleton();
	// The light instance keeps the rect normalized to the atlas size, which is not always a power of two,
	// so round to undo the precision lost in the division.
	Rect2 rect = light_storage->light_instance_get_directional_shadow_atlas_rect(render_shadows[index].light, render_shadows[index].pass);
	const real_t atlas_size = light_storage->directional_shadow_get_size();
	rect.position *= atlas_size;
	rect.size *= atlas_size;
	return Rect2i(Vector2i(rect.position.round()), Vector2i(rect.size.round()));
}

Projection RenderDataRD::get_directional_shadow_split_projection(int p_light, int p_split) const {
	const int index = _get_directional_shadow_index(p_light, p_split);
	if (index < 0) {
		return Projection();
	}
	// Directional shadows are rendered without flipping Y.
	Projection correction;
	correction.set_depth_correction(false);
	return correction * RendererRD::LightStorage::get_singleton()->light_instance_get_shadow_camera(render_shadows[index].light, render_shadows[index].pass);
}

Transform3D RenderDataRD::get_directional_shadow_split_transform(int p_light, int p_split) const {
	const int index = _get_directional_shadow_index(p_light, p_split);
	if (index < 0) {
		return Transform3D();
	}
	return RendererRD::LightStorage::get_singleton()->light_instance_get_shadow_transform(render_shadows[index].light, render_shadows[index].pass);
}
