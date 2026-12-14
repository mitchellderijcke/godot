/**************************************************************************/
/*  test_sdfgi_settings.cpp                                               */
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

TEST_FORCE_LINK(test_sdfgi_settings)

#include "core/config/project_settings.h"
#include "servers/rendering/renderer_rd/environment/gi.h"

namespace TestSDFGISettings {

constexpr const char *CASCADES_PER_FRAME = "rendering/global_illumination/sdfgi/cascades_per_frame";

TEST_CASE("[SDFGI] cascades_per_frame defaults to updating every cascade every frame") {
	ProjectSettings *settings = ProjectSettings::get_singleton();
	REQUIRE_MESSAGE(settings->has_setting(CASCADES_PER_FRAME), "The RenderingServer must register the setting.");

	CHECK(settings->property_get_revert(CASCADES_PER_FRAME) == Variant(0));
	CHECK(int(GLOBAL_GET(CASCADES_PER_FRAME)) == 0);
}

TEST_CASE("[SDFGI] cascades_per_frame is an integer from 0 to the most cascades") {
	const HashMap<StringName, PropertyInfo> &info = ProjectSettings::get_singleton()->get_custom_property_info();
	REQUIRE(info.has(CASCADES_PER_FRAME));

	const PropertyInfo &property = info[CASCADES_PER_FRAME];
	CHECK(property.type == Variant::INT);
	CHECK(property.hint == PROPERTY_HINT_RANGE);
	CHECK(property.hint_string == "0,8,1");
	CHECK(property.hint_string.get_slicec(',', 1).to_int() == int(RendererRD::GI::SDFGI::MAX_CASCADES));
}

TEST_CASE("[SDFGI] cascades_per_frame is only read at startup") {
	List<PropertyInfo> properties;
	ProjectSettings::get_singleton()->get_property_list(&properties);
	bool found = false;
	for (const PropertyInfo &property : properties) {
		if (property.name == CASCADES_PER_FRAME) {
			found = true;
			CHECK((property.usage & PROPERTY_USAGE_RESTART_IF_CHANGED) != 0);
		}
	}
	CHECK(found);
}

TEST_CASE("[SDFGI] Woken probes update until the dynamic light covering them has settled") {
	using SDFGI = RendererRD::GI::SDFGI;
	const uint32_t history_sizes[] = { 5, 10, 15, 20, 25, 30 };
	const uint32_t light_frames[] = { 1, 2, 4, 8, 16 };

	for (uint32_t history_size : history_sizes) {
		for (uint32_t frames : light_frames) {
			// The dynamic light updates before the probes in a frame, so after frames - 1 probe updates it
			// covers the whole cascade, and a full history of probe updates must still follow.
			uint32_t without_bounce = SDFGI::get_probe_settle_frames(history_size, frames, false);
			CHECK(without_bounce >= frames - 1 + history_size);

			// With bounce feedback, each settle history must also cover a full sweep of the dynamic light.
			uint32_t with_bounce = SDFGI::get_probe_settle_frames(history_size, frames, true);
			CHECK(with_bounce >= MAX(history_size, frames) * SDFGI::PROBE_SETTLE_HISTORIES);
			CHECK(with_bounce >= without_bounce);
		}
	}

	// The defaults: 30 frames to converge and 4 to update lights.
	CHECK(SDFGI::get_probe_settle_frames(30, 4, false) == 33);
	CHECK(SDFGI::get_probe_settle_frames(30, 4, true) == 120);
}

} // namespace TestSDFGISettings
