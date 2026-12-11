extends Node3D

# End-to-end check for CompositorEffect.EFFECT_CALLBACK_TYPE_POST_SHADOWS.
#
# A camera looks straight down at a plane lit by a directional light. For each light direction and
# directional shadow mode the scene is rendered three times:
# - without a compositor,
# - with a compositor holding a disabled shadow effect: the image must not change at all,
# - with the effect enabled: it draws a box into the directional shadow atlas only, so the plane must
#   be shadowed where the box's shadow falls and unchanged elsewhere.
#
# Run from the repository root with a rendering device (not --headless):
#   bin/godot.linuxbsd.editor.x86_64 --path tests/rendering/compositor_post_shadows
# Add `--rendering-method mobile` to check the Mobile renderer. User arguments go after `--`:
#   --output-dir=<dir>  save each rendered image as PNG.
#   --baseline          only render without a compositor (runs on engines without the callback type).
#   --measure-frames=N  also print the average render time of N frames without a compositor.
# The exit code is 0 when every check passes and 1 otherwise.

const SHADOW_BOX_EFFECT_PATH := "res://shadow_box_effect.gd"

const BOX_CENTER := Vector3(0, 2, 0)
const BOX_HALF_SIZE := Vector3(1, 1, 1)
# Points on the plane inside and outside the box's shadow, per light direction.
const LIGHTS := [
	{
		name = "light_down",
		rotation_degrees = Vector3(-90, 0, 0),
		shadowed = [Vector3(0, 0, 0), Vector3(0.6, 0, 0.6), Vector3(-0.6, 0, -0.6)],
		lit = [Vector3(2.5, 0, 0), Vector3(-2.5, 0, 0), Vector3(0, 0, 2.5)],
	},
	{
		# Pointing down and towards -Z at 45 degrees, the box's shadow covers -1 < x < 1 and -4 < z < 0.
		name = "light_tilted",
		rotation_degrees = Vector3(-45, 0, 0),
		shadowed = [Vector3(0, 0, -2), Vector3(0.5, 0, -1), Vector3(-0.5, 0, -3)],
		lit = [Vector3(0, 0, 1.5), Vector3(2.5, 0, -2), Vector3(0, 0, -5)],
	},
]
# A shadowed point must be at most this fraction of the brightness of the same point without the effect.
const MAX_SHADOWED_RATIO := 0.5
const SETTLE_FRAMES := 5

const SHADOW_MODES := {
	DirectionalLight3D.SHADOW_ORTHOGONAL: "orthogonal",
	DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS: "parallel_2_splits",
	DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS: "parallel_4_splits",
}

var _camera: Camera3D
var _light: DirectionalLight3D
var _world_environment: WorldEnvironment
var _output_dir := ""
var _baseline := false
var _measure_frames := 0
var _failures := 0


func _ready() -> void:
	_parse_arguments()
	_build_scene()
	await _run()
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
	plane_mesh.size = Vector2(20, 20)
	plane.mesh = plane_mesh
	add_child(plane)

	_light = DirectionalLight3D.new()
	_light.shadow_enabled = true
	add_child(_light)

	_camera = Camera3D.new()
	_camera.position = Vector3(0, 10, 0)
	_camera.rotation_degrees = Vector3(-90, 0, 0)
	_camera.fov = 60
	add_child(_camera)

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

	if _measure_frames > 0:
		await _measure_render_time()

	for light: Dictionary in LIGHTS:
		_light.rotation_degrees = light.rotation_degrees
		for mode: DirectionalLight3D.ShadowMode in SHADOW_MODES:
			_light.directional_shadow_mode = mode
			await _check_configuration("%s_%s" % [light.name, SHADOW_MODES[mode]], light.shadowed, light.lit)

	print("FAILED: %d check(s)" % _failures if _failures > 0 else "PASSED")


func _check_configuration(configuration: String, shadowed_points: Array, lit_points: Array) -> void:
	_world_environment.compositor = null
	var without_compositor := await _render("%s_no_compositor" % configuration)
	if _baseline:
		return

	# Loaded here rather than preloaded so --baseline also runs on engines without the callback type.
	var effect = load(SHADOW_BOX_EFFECT_PATH).new()
	effect.box_center = BOX_CENTER
	effect.box_half_size = BOX_HALF_SIZE
	var compositor := Compositor.new()
	compositor.compositor_effects = [effect]
	_world_environment.compositor = compositor

	effect.enabled = false
	var with_disabled_effect := await _render("%s_disabled_effect" % configuration)
	effect.enabled = true
	var with_effect := await _render("%s_effect" % configuration)

	_check(without_compositor.get_data() == with_disabled_effect.get_data(), "%s: a disabled effect leaves the image unchanged" % configuration)
	for point in shadowed_points:
		var before := _brightness(without_compositor, point)
		var after := _brightness(with_effect, point)
		_check(after <= before * MAX_SHADOWED_RATIO, "%s: %s is shadowed by the effect (%.3f -> %.3f)" % [configuration, point, before, after])
	for point in lit_points:
		var before := _brightness(without_compositor, point)
		var after := _brightness(with_effect, point)
		_check(is_equal_approx(before, after), "%s: %s stays lit (%.3f -> %.3f)" % [configuration, point, before, after])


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


func _brightness(image: Image, world_point: Vector3) -> float:
	var pixel := Vector2i(_camera.unproject_position(world_point))
	return image.get_pixelv(pixel).get_luminance()


func _check(condition: bool, description: String) -> void:
	if condition:
		print("ok: " + description)
	else:
		_failures += 1
		printerr("FAIL: " + description)
