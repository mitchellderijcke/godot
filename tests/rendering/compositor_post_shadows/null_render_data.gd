extends SceneTree

# Regression check: RenderData's directional shadow methods must not crash without a RenderingDevice based
# renderer (for example with --headless or the Compatibility renderer). A RenderDataRD created outside of
# rendering has no directional shadows, so every method must return an empty value.
# Out of bounds errors are expected in the output.
#
# Run from the repository root:
#   bin/godot.linuxbsd.editor.x86_64 --headless --path tests/rendering/compositor_post_shadows -s null_render_data.gd


func _initialize() -> void:
	var render_data := RenderDataRD.new()
	var checks := {
		"get_directional_shadow_atlas_texture()": render_data.get_directional_shadow_atlas_texture() == RID(),
		"get_directional_shadow_light_count()": render_data.get_directional_shadow_light_count() == 0,
		"get_directional_shadow_light(0)": render_data.get_directional_shadow_light(0) == RID(),
		"get_directional_shadow_split_count(0)": render_data.get_directional_shadow_split_count(0) == 0,
		"get_directional_shadow_split_rect(0, 0)": render_data.get_directional_shadow_split_rect(0, 0) == Rect2i(),
		"get_directional_shadow_split_projection(0, 0)": render_data.get_directional_shadow_split_projection(0, 0) == Projection(),
		"get_directional_shadow_split_transform(0, 0)": render_data.get_directional_shadow_split_transform(0, 0) == Transform3D(),
	}
	render_data.free()

	var failures := 0
	for check: String in checks:
		if checks[check]:
			print("ok: %s returns an empty value" % check)
		else:
			failures += 1
			printerr("FAIL: %s returns an empty value" % check)
	print("FAILED: %d check(s)" % failures if failures > 0 else "PASSED")
	quit(1 if failures > 0 else 0)
