extends Node3D

# End-to-end check that skipping MSAA depth resolves in Forward+ never changes the image.
#
# With MSAA, the renderer skips resolving the depth buffer when nothing reads the resolved depth, and
# resolves the depth for transparent shaders straight into the texture they sample instead of copying it
# there. Compositor effects that ask for the resolved depth before and after the transparent pass turn
# both skips off, without changing the image when they do nothing else.
#
# So two viewports with MSAA 4x render the same scene from the same moving camera every frame: one
# without effects, which takes the skips, and one with two such no-op effects, which takes the full
# resolve and copy path. Their images must be identical on every frame of each phase:
# - nothing reads depth,
# - a transparent material reads the depth texture,
# - the same with depth of field, then with TAA, which read the resolved depth after the transparent pass,
# - depth of field alone and TAA alone,
# - a compositor effect after the transparent pass that asks for the resolved depth and shows it in the
#   image, so a stale resolved depth would differ,
# - with the depth pre-pass disabled in the project: screen-space indirect lighting, then an opaque stencil
#   material, which forces a pre-pass on its frames only, then screen-space indirect lighting again; its
#   first frame reads the depth resolved on the last stencil frame. The pre-pass setting is only read at
#   startup, so the test runs these phases in a second engine process, on a copy of this project in the
#   temporary directory with an override.cfg that disables the pre-pass.
# The camera moves every frame, so a depth resolved on an earlier frame shows up as changed pixels.
# The test also fails on any error the engine logs.
#
# Run from the repository root with a rendering device (not --headless), using Forward+:
#   bin/godot.linuxbsd.editor.x86_64 --path tests/rendering/msaa_depth_resolve
# The exit code is 0 when every check passes and 1 otherwise.

const ErrorLogger := preload("res://error_logger.gd")
const ResolvedDepthEffect := preload("res://resolved_depth_effect.gd")

const VIEWPORT_SIZE := Vector2i(320, 240)
const PHASE_FRAMES := 6
const PREPASS_SETTING := "rendering/driver/depth_prepass/enable"
const PROJECT_FILES: Array[String] = ["project.godot", "main.tscn", "main.gd", "resolved_depth_effect.gd", "error_logger.gd"]

const DEPTH_READER_SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
void fragment() {
	float depth = texture(depth_tex, SCREEN_UV).r;
	vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	float scene_z = -view.z / view.w;
	ALBEDO = vec3(fract(scene_z * 0.7), clamp((scene_z + VERTEX.z) * 0.5, 0.0, 1.0), 0.3);
	ALPHA = 0.6;
}
"""

var _failures := 0
var _error_logger := ErrorLogger.new()
var _env: Environment
var _attributes: CameraAttributesPractical
var _skipping: SubViewport
var _forced: SubViewport
var _cameras: Array[Camera3D] = []
var _depth_reader: MeshInstance3D
var _stencil_writer: MeshInstance3D
var _frame := 0


func _ready() -> void:
	OS.add_logger(_error_logger)
	_build_scene()
	await RenderingServer.frame_post_draw
	_check(RenderingServer.get_current_rendering_method() == "forward_plus", "the test needs the Forward+ renderer")

	if ProjectSettings.get_setting(PREPASS_SETTING):
		await _run_phase("nothing reads depth", {})
		await _run_phase("transparent depth reader", { reader = true })
		await _run_phase("transparent depth reader and depth of field", { reader = true, dof = true })
		await _run_phase("transparent depth reader and TAA", { reader = true, taa = true })
		await _run_phase("depth of field", { dof = true })
		await _run_phase("TAA", { taa = true })
		await _run_phase("transparent depth reader and an effect showing the resolved depth", { reader = true, show_depth = true })
		_run_without_depth_prepass()
	else:
		await _run_phase("no depth pre-pass, SSIL", { ssil = true })
		await _run_phase("no depth pre-pass, stencil material", { stencil = true })
		await _run_phase("no depth pre-pass, SSIL after the stencil material", { ssil = true })

	for error in _error_logger.take_errors():
		_fail("the engine logged an error: %s" % error)
	print("MSAA depth resolve test: %s" % ("FAILED (%d)" % _failures if _failures > 0 else "PASSED"))
	get_tree().quit(1 if _failures > 0 else 0)


# Runs this test in a second engine process on a copy of the project that disables the depth pre-pass.
func _run_without_depth_prepass() -> void:
	var copy := OS.get_temp_dir().path_join("msaa_depth_resolve_%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(copy)
	for file in PROJECT_FILES:
		DirAccess.copy_absolute(ProjectSettings.globalize_path("res://" + file), copy.path_join(file))
	var override := FileAccess.open(copy.path_join("override.cfg"), FileAccess.WRITE)
	override.store_string("[rendering]\n\ndriver/depth_prepass/enable=false\n")
	override.close()
	var output := []
	var exit_code := OS.execute(OS.get_executable_path(), ["--path", copy, "--rendering-method", "forward_plus"], output, true)
	print("".join(output).strip_edges())
	_check(exit_code == 0, "the run without a depth pre-pass failed (exit code %d)" % exit_code)
	_remove_recursive(copy)


func _remove_recursive(path: String) -> void:
	for directory in DirAccess.get_directories_at(path):
		_remove_recursive(path.path_join(directory))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)


func _process(_delta: float) -> void:
	# The same deterministic motion for both cameras, so a stale depth buffer shows up in the image.
	_frame += 1
	for camera in _cameras:
		camera.position = Vector3(0.15 * sin(_frame * 0.7), 2.0 + 0.1 * cos(_frame * 0.5), 6.0 - 0.05 * (_frame % 7))


func _run_phase(phase: String, config: Dictionary) -> void:
	_depth_reader.visible = config.get("reader", false)
	_stencil_writer.visible = config.get("stencil", false)
	_attributes.dof_blur_far_enabled = config.get("dof", false)
	_attributes.dof_blur_near_enabled = config.get("dof", false)
	_env.ssil_enabled = config.get("ssil", false)
	var phase_effects: Array[CompositorEffect] = []
	if config.get("show_depth", false):
		phase_effects.append(ResolvedDepthEffect.new(CompositorEffect.EFFECT_CALLBACK_TYPE_POST_TRANSPARENT, true))
	var forcing_effects: Array[CompositorEffect] = [
		ResolvedDepthEffect.new(CompositorEffect.EFFECT_CALLBACK_TYPE_PRE_TRANSPARENT, false),
		ResolvedDepthEffect.new(CompositorEffect.EFFECT_CALLBACK_TYPE_POST_TRANSPARENT, false),
	]
	for viewport: SubViewport in [_skipping, _forced]:
		viewport.use_taa = config.get("taa", false)
		var camera: Camera3D = viewport.get_child(0)
		camera.compositor.compositor_effects = phase_effects + (forcing_effects if viewport == _forced else [] as Array[CompositorEffect])

	for frame in PHASE_FRAMES:
		await RenderingServer.frame_post_draw
		_compare(phase, frame + 1)


func _compare(phase: String, frame: int) -> void:
	var skipping := _skipping.get_texture().get_image()
	var forced := _forced.get_texture().get_image()
	skipping.convert(Image.FORMAT_RGBA8)
	forced.convert(Image.FORMAT_RGBA8)
	if skipping.get_data() == forced.get_data():
		return
	var differing := 0
	for y in skipping.get_height():
		for x in skipping.get_width():
			if skipping.get_pixel(x, y) != forced.get_pixel(x, y):
				differing += 1
	_fail("%s, frame %d: %d pixels differ from the full resolve path" % [phase, frame, differing])


func _check(condition: bool, message: String) -> void:
	if not condition:
		_fail(message)


func _fail(message: String) -> void:
	_failures += 1
	printerr("FAIL: ", message)


func _build_scene() -> void:
	_env = Environment.new()
	_env.background_mode = Environment.BG_COLOR
	_env.background_color = Color(0.2, 0.3, 0.5)
	_attributes = CameraAttributesPractical.new()
	_attributes.dof_blur_far_distance = 6.0
	_attributes.dof_blur_near_distance = 2.5

	var container := HBoxContainer.new()
	add_child(container)
	_skipping = _add_viewport(container)
	_forced = _add_viewport(container)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	add_child(sun)
	var omni := OmniLight3D.new()
	omni.position = Vector3(1, 1, 1)
	omni.omni_range = 4.0
	add_child(omni)

	_add_box(Vector3(0, -0.5, 0), Vector3(20, 1, 20), Color(0.6, 0.6, 0.6))
	for i in 6:
		_add_box(Vector3(-3 + i * 1.3, 0.5 + 0.2 * i, -i * 1.5), Vector3(0.8, 1.0 + 0.3 * i, 0.8), Color.from_hsv(i / 6.0, 0.7, 0.9))

	_depth_reader = MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = Vector2(8, 3)
	_depth_reader.mesh = quad
	var shader := Shader.new()
	shader.code = DEPTH_READER_SHADER
	var reader_material := ShaderMaterial.new()
	reader_material.shader = shader
	_depth_reader.material_override = reader_material
	_depth_reader.position = Vector3(0, 1.0, -1.0)
	_depth_reader.rotation_degrees = Vector3(0, 20, 0)
	add_child(_depth_reader)

	_stencil_writer = _add_box(Vector3(2.5, 0.6, 1.0), Vector3(0.6, 0.6, 0.6), Color(1, 0.5, 0))
	var stencil_material: StandardMaterial3D = _stencil_writer.material_override
	stencil_material.stencil_mode = BaseMaterial3D.STENCIL_MODE_CUSTOM
	stencil_material.stencil_flags = BaseMaterial3D.STENCIL_FLAG_WRITE
	stencil_material.stencil_reference = 1


func _add_viewport(container: HBoxContainer) -> SubViewport:
	var viewport_container := SubViewportContainer.new()
	container.add_child(viewport_container)
	var viewport := SubViewport.new()
	viewport.size = VIEWPORT_SIZE
	viewport.msaa_3d = Viewport.MSAA_4X
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	viewport_container.add_child(viewport)
	var camera := Camera3D.new()
	camera.rotation_degrees = Vector3(-15, 0, 0)
	camera.environment = _env
	camera.attributes = _attributes
	camera.compositor = Compositor.new()
	viewport.add_child(camera)
	camera.make_current()
	_cameras.append(camera)
	return viewport


func _add_box(pos: Vector3, size: Vector3, color: Color) -> MeshInstance3D:
	var box := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	box.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.2
	box.material_override = material
	box.position = pos
	add_child(box)
	return box
