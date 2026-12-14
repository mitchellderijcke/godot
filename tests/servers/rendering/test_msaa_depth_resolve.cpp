/**************************************************************************/
/*  test_msaa_depth_resolve.cpp                                           */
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

TEST_FORCE_LINK(test_msaa_depth_resolve)

#ifdef RD_ENABLED

#include "servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.h"

namespace TestMSAADepthResolve {

using RendererSceneRenderImplementation::RenderForwardClustered;
using PostTransparentDepthReaders = RenderForwardClustered::PostTransparentDepthReaders;

TEST_CASE("[ForwardClustered][MSAA] Depth read only by transparent shaders is resolved straight into the back depth texture") {
	CHECK(RenderForwardClustered::get_pre_transparent_depth_resolve(true, false, true) == RenderForwardClustered::PRE_TRANSPARENT_DEPTH_RESOLVE_BACK_DEPTH);
}

TEST_CASE("[ForwardClustered][MSAA] Depth read before the transparent pass is resolved into the depth texture") {
	CHECK(RenderForwardClustered::get_pre_transparent_depth_resolve(true, true, true) == RenderForwardClustered::PRE_TRANSPARENT_DEPTH_RESOLVE_DEPTH_TEXTURE);
	CHECK(RenderForwardClustered::get_pre_transparent_depth_resolve(false, true, true) == RenderForwardClustered::PRE_TRANSPARENT_DEPTH_RESOLVE_DEPTH_TEXTURE);
	CHECK(RenderForwardClustered::get_pre_transparent_depth_resolve(false, true, false) == RenderForwardClustered::PRE_TRANSPARENT_DEPTH_RESOLVE_DEPTH_TEXTURE);
	// Without a back depth texture to resolve into, the depth texture is resolved and copied as before.
	CHECK(RenderForwardClustered::get_pre_transparent_depth_resolve(true, false, false) == RenderForwardClustered::PRE_TRANSPARENT_DEPTH_RESOLVE_DEPTH_TEXTURE);
}

TEST_CASE("[ForwardClustered][MSAA] Depth nobody reads before the transparent pass is not resolved") {
	CHECK(RenderForwardClustered::get_pre_transparent_depth_resolve(false, false, true) == RenderForwardClustered::PRE_TRANSPARENT_DEPTH_RESOLVE_NONE);
	CHECK(RenderForwardClustered::get_pre_transparent_depth_resolve(false, false, false) == RenderForwardClustered::PRE_TRANSPARENT_DEPTH_RESOLVE_NONE);
}

TEST_CASE("[ForwardClustered][MSAA] Each reader after the transparent pass gets a resolved depth") {
	PostTransparentDepthReaders readers;

	SUBCASE("The next frame, without a depth pre-pass") {
		readers.next_frame = true;
	}
	SUBCASE("TAA or upscaling") {
		readers.temporal = true;
	}
	SUBCASE("Depth of field") {
		readers.depth_of_field = true;
	}
	SUBCASE("A compositor effect that asks for resolved depth") {
		readers.compositor_effect = true;
	}
	SUBCASE("A depth target override") {
		readers.depth_override = true;
	}
	SUBCASE("A debug draw mode") {
		readers.debug_draw = true;
	}

	CHECK(RenderForwardClustered::needs_post_transparent_depth_resolve(readers));
}

TEST_CASE("[ForwardClustered][MSAA] Depth nobody reads after the transparent pass is not resolved") {
	CHECK_FALSE(RenderForwardClustered::needs_post_transparent_depth_resolve(PostTransparentDepthReaders()));
}

} // namespace TestMSAADepthResolve

#endif // RD_ENABLED
