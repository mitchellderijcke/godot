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
// this frame: one per split, grouped by light, with each light's splits in order.

int RenderDataRD::_find_directional_shadow_light(int p_light) const {
	int light = -1;
	RID previous_light_instance;
	for (uint32_t i = 0; i < directional_shadows.size(); i++) {
		const RID light_instance = render_shadows[directional_shadows[i]].light;
		if (light_instance != previous_light_instance) {
			light++;
			if (light == p_light) {
				return i;
			}
			previous_light_instance = light_instance;
		}
	}
	return -1;
}

int RenderDataRD::_get_directional_shadow_index(int p_light, int p_split) const {
	ERR_FAIL_INDEX_V(p_split, get_directional_shadow_split_count(p_light), -1);
	return directional_shadows[_find_directional_shadow_light(p_light) + p_split];
}

RID RenderDataRD::get_directional_shadow_atlas_texture() const {
	return RendererRD::LightStorage::get_singleton()->directional_shadow_get_texture();
}

RID RenderDataRD::get_directional_shadow_atlas_framebuffer() const {
	return RendererRD::LightStorage::get_singleton()->direction_shadow_get_fb();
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
	ERR_FAIL_INDEX_V(p_light, get_directional_shadow_light_count(), RID());
	const RID light_instance = render_shadows[directional_shadows[_find_directional_shadow_light(p_light)]].light;
	return RendererRD::LightStorage::get_singleton()->light_instance_get_base_light(light_instance);
}

int RenderDataRD::get_directional_shadow_split_count(int p_light) const {
	ERR_FAIL_INDEX_V(p_light, get_directional_shadow_light_count(), 0);
	const int first = _find_directional_shadow_light(p_light);
	const RID light_instance = render_shadows[directional_shadows[first]].light;
	int count = 0;
	for (uint32_t i = first; i < directional_shadows.size() && render_shadows[directional_shadows[i]].light == light_instance; i++) {
		count++;
	}
	return count;
}

Rect2i RenderDataRD::get_directional_shadow_split_rect(int p_light, int p_split) const {
	const int index = _get_directional_shadow_index(p_light, p_split);
	ERR_FAIL_COND_V(index < 0, Rect2i());
	RendererRD::LightStorage *light_storage = RendererRD::LightStorage::get_singleton();
	// The light instance keeps the rect normalized to the atlas size, a power of two, so scaling back is exact.
	Rect2 rect = light_storage->light_instance_get_directional_shadow_atlas_rect(render_shadows[index].light, render_shadows[index].pass);
	const float atlas_size = light_storage->directional_shadow_get_size();
	rect.position *= atlas_size;
	rect.size *= atlas_size;
	return Rect2i(rect);
}

Projection RenderDataRD::get_directional_shadow_split_projection(int p_light, int p_split) const {
	const int index = _get_directional_shadow_index(p_light, p_split);
	ERR_FAIL_COND_V(index < 0, Projection());
	// Directional shadows are rendered without flipping Y.
	Projection correction;
	correction.set_depth_correction(false);
	return correction * RendererRD::LightStorage::get_singleton()->light_instance_get_shadow_camera(render_shadows[index].light, render_shadows[index].pass);
}

Transform3D RenderDataRD::get_directional_shadow_split_transform(int p_light, int p_split) const {
	const int index = _get_directional_shadow_index(p_light, p_split);
	ERR_FAIL_COND_V(index < 0, Transform3D());
	return RendererRD::LightStorage::get_singleton()->light_instance_get_shadow_transform(render_shadows[index].light, render_shadows[index].pass);
}
