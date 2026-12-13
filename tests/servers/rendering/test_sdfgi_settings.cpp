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
}

} // namespace TestSDFGISettings
