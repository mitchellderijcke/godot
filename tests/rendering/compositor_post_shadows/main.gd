extends Node3D

# End-to-end check for CompositorEffect.EFFECT_CALLBACK_TYPE_POST_SHADOWS and the directional shadow
# methods of RenderData.
#
# A tilted camera looks over a plane lit by a directional light. A built-in box mesh casts a shadow, and
# shadow_box_effect.gd draws more boxes, at increasing distances so their shadows land in every split,
# into the directional shadow atlas only. Each configuration is rendered three times:
# - without a compositor,
# - with a compositor holding disabled effects: the image must not change at all,
# - with the effects enabled. Each point of a grid on the plane is classified from the scene geometry:
#   points in the shadow of the drawn boxes must darken, every other point (including the built-in box's
#   shadow) must keep exactly the same color, and the shadows must cover every split of the light.
#   The values RenderData reported to the effects must match the scene, and no error may be logged.
#
# Run from the repository root with a rendering device (not --headless):
#   bin/godot.linuxbsd.editor.x86_64 --path tests/rendering/compositor_post_shadows
# Add `--rendering-method mobile` for the Mobile renderer, `--render-thread separate` for a separate
# render thread. User arguments go after `--`:
#   --output-dir=<dir>  save each rendered image as PNG.
#   --baseline          only render without a compositor (runs on engines without the callback type).
#   --measure-frames=N  also print the average render time of N frames without a compositor.
# The exit code is 0 when every check passes and 1 otherwise.
#
# Also run null_render_data.gd, which needs no rendering device:
#   bin/godot.linuxbsd.editor.x86_64 --headless --path tests/rendering/compositor_post_shadows -s null_render_data.gd

const SHADOW_BOX_EFFECT_PATH := "res://shadow_box_effect.gd"
const ErrorLogger := preload("res://error_logger.gd")

const CAMERA_POSITION := Vector3(0, 8, 12)
const CAMERA_TARGET := Vector3(0, 0, -15)
# Floating, so its shadow is visible from the camera even when the light points straight down.
const BUILT_IN_BOX := AABB(Vector3(3.5, 1.5, 1.5), Vector3(2, 2, 2))
# Larger boxes further away, so each shadow covers enough pixels in its split.
const DRAWN_BOXES: Array[AABB] = [
	AABB(Vector3(-0.6, 0.4, 1.4), Vector3(1.2, 1.2, 1.2)),
	AABB(Vector3(-3, 0.5, -4), Vector3(2, 2, 2)),
	AABB(Vector3(0.5, 0.5, -14.5), Vector3(3, 3, 3)),
	AABB(Vector3(-2.5, 0.5, -30.5), Vector3(5, 5, 5)),
]

const SHADOW_MAX_DISTANCE := 60.0
const SPLIT_OFFSETS: Array[float] = [0.25, 0.4, 0.65]
# Shadows fade out from 80% of the maximum distance, so points beyond this are not checked.
const MAX_CHECKED_DEPTH := 0.75 * SHADOW_MAX_DISTANCE
const RESIZED_ATLAS_SIZE := 2048

# Points this close to a shadow's edge (in meters, growing with the distance to the camera) are not
# checked, since shadow filtering blurs the edge.
const EDGE_MARGIN := 0.15
const EDGE_MARGIN_PER_METER := 0.01
const GRID_STEP := 0.5
const GRID_MIN := Vector2(-12, -45)
const GRID_MAX := Vector2(12, 12)

# A point in the drawn boxes' shadow must be at most this fraction of its brightness without the effect.
const MAX_SHADOWED_RATIO := 0.5
# A point in the built-in box's shadow must be darker than this.
const MAX_SHADOWED_BRIGHTNESS := 0.4
const SETTLE_FRAMES := 5

const LIGHT_DIRECTIONS := {
	"light_down": Vector3(-90, 0, 0),
	"light_tilted": Vector3(-50, 25, 0),
}
const SHADOW_MODES := {
	"orthogonal": DirectionalLight3D.SHADOW_ORTHOGONAL,
	"parallel_2_splits": DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS,
	"parallel_4_splits": DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS,
}
const SPLIT_COUNTS := {
	DirectionalLight3D.SHADOW_ORTHOGONAL: 1,
	DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS: 2,
	DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS: 4,
}

var _camera: Camera3D
var _lights: Array[DirectionalLight3D] = []
var _world_environment: WorldEnvironment
var _error_logger := ErrorLogger.new()
var _atlas_size: int = ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/size")
var _output_dir := ""
var _baseline := false
var _measure_frames := 0
var _failures := 0


func _ready() -> void:
	OS.add_logger(_error_logger)
	_parse_arguments()
	_build_scene()
	await _run()
	OS.remove_logger(_error_logger)
	get_tree().quit(1 if _failures > 0 else 0)


func _parse_arguments() -> void:
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--output-dir="):
			_output_dir = argument.trim_prefix("--output-dir=")
		elif argument == "--baseline":
			_baseline = true
		elif argument.begins_with("--measure-frames="):
			_measure_frames = argument.trim_prefix("--measure-frames=").to_int()


func _build_scene() -> void:
	var plane := MeshInstance3D.new()
	var plane_mesh := PlaneMesh.new()
	plane_mesh.size = Vector2(200, 200)
	plane.mesh = plane_mesh
	add_child(plane)

	var built_in_box := MeshInstance3D.new()
	var box_mesh := BoxMesh.new()
	box_mesh.size = BUILT_IN_BOX.size
	built_in_box.mesh = box_mesh
	built_in_box.position = BUILT_IN_BOX.get_center()
	add_child(built_in_box)

	# The second light only casts shadows in the multiple light configuration.
	for i in 2:
		var light := DirectionalLight3D.new()
		light.shadow_enabled = true
		light.visible = i == 0
		light.directional_shadow_max_distance = SHADOW_MAX_DISTANCE
		light.directional_shadow_split_1 = SPLIT_OFFSETS[0]
		light.directional_shadow_split_2 = SPLIT_OFFSETS[1]
		light.directional_shadow_split_3 = SPLIT_OFFSETS[2]
		add_child(light)
		_lights.append(light)

	_camera = Camera3D.new()
	_camera.fov = 60
	add_child(_camera)
	_camera.look_at_from_position(CAMERA_POSITION, CAMERA_TARGET)

	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color.BLACK
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color.WHITE
	environment.ambient_light_energy = 0.1
	_world_environment = WorldEnvironment.new()
	_world_environment.environment = environment
	add_child(_world_environment)


func _run() -> void:
	print("Rendering method: %s" % RenderingServer.get_current_rendering_method())
	print("Rendering device: %s" % RenderingServer.get_video_adapter_name())
	print("Directional shadow atlas size: %d" % _atlas_size)

	if _measure_frames > 0:
		await _measure_render_time()

	for direction_name: String in LIGHT_DIRECTIONS:
		_lights[0].rotation_degrees = LIGHT_DIRECTIONS[direction_name]
		_lights[1].rotation_degrees = LIGHT_DIRECTIONS[direction_name]
		for mode_name: String in SHADOW_MODES:
			_lights[0].directional_shadow_mode = SHADOW_MODES[mode_name]
			await _check_configuration("%s_%s" % [direction_name, mode_name])
		_lights[0].directional_shadow_blend_splits = true
		await _check_configuration("%s_parallel_4_splits_blended" % direction_name)
		_lights[0].directional_shadow_blend_splits = false

	# The light is tilted from here on; both lights point the same way, so their shadows coincide.
	_lights[0].directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	_lights[1].directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	_lights[1].visible = true
	await _check_configuration("two_lights")
	_lights[1].visible = false

	get_viewport().msaa_3d = Viewport.MSAA_4X
	await _check_configuration("msaa_4x")
	get_viewport().msaa_3d = Viewport.MSAA_DISABLED

	await _check_atlas_resize()

	print("FAILED: %d check(s)" % _failures if _failures > 0 else "PASSED")


# Resizing the atlas frees it. On a frame without directional shadows the effects must then get no atlas
# at all, and once shadows are back they must draw into the new atlas.
func _check_atlas_resize() -> void:
	for light in _lights:
		light.shadow_enabled = false
	RenderingServer.directional_shadow_atlas_set_size(RESIZED_ATLAS_SIZE, ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/16_bits"))
	_atlas_size = RESIZED_ATLAS_SIZE

	if not _baseline:
		var effects := _create_effects()
		_world_environment.compositor = _create_compositor(effects)
		_error_logger.take_errors()
		await _render("atlas_resized_without_shadows")
		for effect in effects:
			var report: Dictionary = effect.get_report()
			_check(report.atlas_texture == RID() and report.lights.is_empty(), "atlas_resized_without_shadows: %s effect gets no atlas" % _callback_name(effect))
		_check_no_errors("atlas_resized_without_shadows")

	for light in _lights:
		light.shadow_enabled = true
	await _check_configuration("atlas_resized")


func _check_configuration(configuration: String) -> void:
	_world_environment.compositor = null
	_error_logger.take_errors()
	var without_compositor := await _render("%s_no_compositor" % configuration)
	if _baseline:
		return

	var effects := _create_effects()
	_world_environment.compositor = _create_compositor(effects)
	for effect in effects:
		effect.enabled = false
	var with_disabled_effects := await _render("%s_disabled_effects" % configuration)
	for effect in effects:
		effect.enabled = true
	var with_effects := await _render("%s_effects" % configuration)

	_check(without_compositor.get_data() == with_disabled_effects.get_data(), "%s: disabled effects leave the image unchanged" % configuration)
	_check_pixels(configuration, without_compositor, with_effects)
	_check_reports(configuration, effects)
	_check_no_errors(configuration)


# Returns an effect that draws the boxes after the shadows and one that only records before them.
func _create_effects() -> Array:
	# Loaded here rather than preloaded, and created with its default callback type rather than naming
	# EFFECT_CALLBACK_TYPE_POST_SHADOWS here, so --baseline also runs on engines without that callback type.
	var shadow_box_effect: GDScript = load(SHADOW_BOX_EFFECT_PATH)
	var post_shadows = shadow_box_effect.new()
	post_shadows.boxes = DRAWN_BOXES
	var pre_opaque = shadow_box_effect.new(CompositorEffect.EFFECT_CALLBACK_TYPE_PRE_OPAQUE)
	return [post_shadows, pre_opaque]


func _create_compositor(effects: Array) -> Compositor:
	var compositor_effects: Array[CompositorEffect] = []
	compositor_effects.assign(effects)
	var compositor := Compositor.new()
	compositor.compositor_effects = compositor_effects
	return compositor


func _check_pixels(configuration: String, before: Image, after: Image) -> void:
	var light_direction := -_lights[0].global_basis.z
	var split_count: int = SPLIT_COUNTS[_lights[0].directional_shadow_mode]
	var shadowed_splits := {}
	var counts := { shadowed = 0, unaffected = 0, built_in_shadowed = 0 }
	var failures := PackedStringArray()

	var x := GRID_MIN.x
	while x <= GRID_MAX.x:
		var z := GRID_MIN.y
		while z <= GRID_MAX.y:
			var point := Vector3(x, 0, z)
			z += GRID_STEP
			if not _is_checkable(point):
				continue
			var depth := _view_depth(point)
			var margin := EDGE_MARGIN + EDGE_MARGIN_PER_METER * depth
			var in_drawn_shadow := _in_shadow(point, light_direction, DRAWN_BOXES, -margin)
			var near_drawn_shadow := _in_shadow(point, light_direction, DRAWN_BOXES, margin)
			var in_built_in_shadow := _in_shadow(point, light_direction, [BUILT_IN_BOX], -margin)
			var near_built_in_shadow := _in_shadow(point, light_direction, [BUILT_IN_BOX], margin)
			var pixel := Vector2i(_camera.unproject_position(point))
			var brightness_before := before.get_pixelv(pixel).get_luminance()
			var brightness_after := after.get_pixelv(pixel).get_luminance()

			if in_drawn_shadow and not near_built_in_shadow:
				counts.shadowed += 1
				shadowed_splits[_split_index(depth, split_count)] = true
				if brightness_after > brightness_before * MAX_SHADOWED_RATIO:
					failures.append("%s should be shadowed (%.3f -> %.3f)" % [point, brightness_before, brightness_after])
			elif not near_drawn_shadow:
				counts.unaffected += 1
				if before.get_pixelv(pixel) != after.get_pixelv(pixel):
					failures.append("%s should be unchanged (%.3f -> %.3f)" % [point, brightness_before, brightness_after])
				if in_built_in_shadow:
					counts.built_in_shadowed += 1
					if brightness_before > MAX_SHADOWED_BRIGHTNESS:
						failures.append("%s should be in the built-in box's shadow (%.3f)" % [point, brightness_before])

		x += GRID_STEP

	_check(failures.is_empty(), "%s: pixels match the geometry (%d shadowed, %d unchanged of which %d in the built-in shadow)%s" % [configuration, counts.shadowed, counts.unaffected, counts.built_in_shadowed, "" if failures.is_empty() else ":\n\t" + "\n\t".join(failures.slice(0, 10))])
	_check(counts.built_in_shadowed > 0, "%s: the built-in box's shadow is checked" % configuration)
	_check(shadowed_splits.size() == split_count, "%s: the drawn shadows cover every split (%s of %d)" % [configuration, shadowed_splits.keys(), split_count])


func _check_reports(configuration: String, effects: Array) -> void:
	var post_shadows_report: Dictionary = effects[0].get_report()
	var expected_lights := {}
	for light in _lights:
		if light.visible and light.shadow_enabled:
			expected_lights[light.get_base()] = light
	var reported_lights: Array = post_shadows_report.lights

	_check(post_shadows_report.atlas_texture_exists, "%s: post shadows effect gets the atlas texture" % configuration)
	_check(reported_lights.size() == expected_lights.size(), "%s: post shadows effect gets %d light(s) (got %d)" % [configuration, expected_lights.size(), reported_lights.size()])
	for i in reported_lights.size():
		var reported: Dictionary = reported_lights[i]
		var light: DirectionalLight3D = expected_lights.get(reported.light)
		_check(light != null, "%s: reported light %d is a shadow casting light of the scene" % [configuration, i])
		if light == null:
			continue
		var light_rect := _expected_light_rect(i, reported_lights.size())
		var expected_splits := []
		for split in SPLIT_COUNTS[light.directional_shadow_mode]:
			expected_splits.append(_expected_split_rect(light_rect, light.directional_shadow_mode, split))
		_check(reported.splits == expected_splits, "%s: light %d split rects %s match the atlas layout %s" % [configuration, i, reported.splits, expected_splits])

	var pre_opaque_report: Dictionary = effects[1].get_report()
	_check(pre_opaque_report.atlas_texture == RID() and pre_opaque_report.lights.is_empty(), "%s: pre opaque effect gets no shadows, as they are not rendered yet" % configuration)


func _check_no_errors(configuration: String) -> void:
	var errors := _error_logger.take_errors()
	_check(errors.is_empty(), "%s: no errors logged%s" % [configuration, "" if errors.is_empty() else ":\n\t" + "\n\t".join(errors.slice(0, 10))])


# The rect of the atlas for the light rendered at `index` of `count`, laid out like the light storage does.
func _expected_light_rect(index: int, count: int) -> Rect2i:
	var columns := 1
	var rows := 1
	while columns * rows < count:
		if columns == rows:
			columns *= 2
		else:
			rows *= 2
	var size := Vector2i(_atlas_size / columns, _atlas_size / rows)
	return Rect2i(Vector2i(size.x * (index % columns), size.y * (index / columns)), size)


func _expected_split_rect(light_rect: Rect2i, mode: DirectionalLight3D.ShadowMode, split: int) -> Rect2i:
	match mode:
		DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS:
			var size := light_rect.size / 2
			return Rect2i(light_rect.position + Vector2i(split % 2, split / 2) * size, size)
		DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS:
			var size := Vector2i(light_rect.size.x, light_rect.size.y / 2)
			return Rect2i(light_rect.position + Vector2i(0, split * size.y), size)
	return light_rect


# Whether a point of the plane is on screen, not hidden by the built-in box, and close enough to have shadows.
func _is_checkable(point: Vector3) -> bool:
	if _camera.is_position_behind(point) or _view_depth(point) > MAX_CHECKED_DEPTH:
		return false
	var pixel := _camera.unproject_position(point)
	if not Rect2(Vector2(1, 1), get_viewport().get_visible_rect().size - Vector2(2, 2)).has_point(pixel):
		return false
	return not BUILT_IN_BOX.grow(0.1).intersects_segment(_camera.global_position, point)


# Whether a ray from the point towards the light hits one of the boxes, grown (or shrunk) by `margin`.
func _in_shadow(point: Vector3, light_direction: Vector3, boxes: Array, margin: float) -> bool:
	for box: AABB in boxes:
		if box.grow(margin).intersects_ray(point, -light_direction) != null:
			return true
	return false


func _view_depth(point: Vector3) -> float:
	return -(_camera.global_transform.affine_inverse() * point).z


# The split a point at this view depth is shadowed by; splits are chosen by depth like the renderer does.
func _split_index(depth: float, split_count: int) -> int:
	var near := _camera.near
	for split in split_count - 1:
		if depth < near + SPLIT_OFFSETS[split] * (SHADOW_MAX_DISTANCE - near):
			return split
	return split_count - 1


func _callback_name(effect) -> String:
	return "pre opaque" if effect.effect_callback_type == CompositorEffect.EFFECT_CALLBACK_TYPE_PRE_OPAQUE else "post shadows"


func _render(name: String) -> Image:
	for i in SETTLE_FRAMES:
		await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	if not _output_dir.is_empty():
		image.save_png(_output_dir.path_join("%s_%s.png" % [RenderingServer.get_current_rendering_method(), name]))
	return image


func _measure_render_time() -> void:
	var viewport_rid := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(viewport_rid, true)
	for i in SETTLE_FRAMES:
		await RenderingServer.frame_post_draw
	var cpu_total := 0.0
	var gpu_total := 0.0
	for i in _measure_frames:
		await RenderingServer.frame_post_draw
		cpu_total += RenderingServer.viewport_get_measured_render_time_cpu(viewport_rid)
		gpu_total += RenderingServer.viewport_get_measured_render_time_gpu(viewport_rid)
	RenderingServer.viewport_set_measure_render_time(viewport_rid, false)
	print("Average render time over %d frames without a compositor: CPU %.4f ms, GPU %.4f ms" % [_measure_frames, cpu_total / _measure_frames, gpu_total / _measure_frames])


func _check(condition: bool, description: String) -> void:
	if condition:
		print("ok: " + description)
	else:
		_failures += 1
		printerr("FAIL: " + description)
