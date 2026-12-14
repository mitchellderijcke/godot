extends Node3D

# End-to-end check that screen-space reflections (SSR) reach surfaces under the 0.7 roughness
# cutoff and nothing else.
#
# A camera looks over a metal floor at a bright wall that SSR can reflect. The floor is made of strips
# of different roughness, from left to right 0.05, 0.65, 0.70, 0.72 and 0.9. The glossy strip turns
# by half a turn every frame, which leaves its pixels unchanged but makes the renderer treat it as
# moving (moving objects store their roughness differently). The viewport has an odd width and height.
# Each phase renders the same view with SSR on and off and compares:
# - all strips: the strips at 0.05 and 0.65 reflect the wall; the strips at 0.70, 0.72 and 0.9 are
#   unchanged by SSR.
# - all matte: every strip becomes matte, a glossy transparent panel stands in front of the floor and
#   a glossy decal lies on it. No opaque pixel can show a reflection now, so SSR must not change the
#   image at all, also not on the panel or the decal. The decal is glossy only when shading, so it
#   would read the SSR output although the SSR passes see a matte floor; on a frame without a
#   reflective pixel the opaque pass skips that read. This phase directly follows the reflective one
#   with SSR kept on, so reflections left over from the previous frames would show up on the decal;
#   it checks its first frame and its last, after several frames without a reflective pixel.
# - only the moving strip glossy, directly after the matte phase: it reflects the wall again, already
#   on the first frame, so the opaque pass must not skip the SSR read on a frame that has a reflective
#   pixel again.
# - non-metal floor, the strip at 0.05 with the default specular and the strip at 0.9 made glossy
#   but with no specular: the first reflects the wall, the second is unchanged by SSR.
# - all strips with full size SSR, which has no reflective flag to skip by: the same checks as the
#   first phase.
# - all matte again in a resized viewport, whose new SSR output must not show on the decal either.
# The test also fails on any error the engine logs.
#
# Run from the repository root with a rendering device (not --headless), using Forward+:
#   bin/godot.linuxbsd.editor.x86_64 --path tests/rendering/ssr_roughness
# The exit code is 0 when every check passes and 1 otherwise.

const ErrorLogger := preload("res://error_logger.gd")

const GLOSSY_ROUGHNESS := 0.05
const MATTE_ROUGHNESS := 0.9
# Strips from left to right: roughness, and whether SSR must show on it.
const STRIPS: Array[Array] = [
	[GLOSSY_ROUGHNESS, true],
	[0.65, true],
	[0.70, false],
	[0.72, false],
	[MATTE_ROUGHNESS, false],
]
const FLOOR_LEFT := -4.0
const NARROW_STRIP_WIDTH := 0.8
const WIDE_STRIP_WIDTH := 2.4
const WARMUP_FRAMES := 8 # SSR traces the previous frame, so let the image settle. Even, see _process().
const PATCH_SIZE := 9
# A strip reflecting the wall must differ clearly from one that does not. Near the cutoff the
# reflection fades out, so 0.65 shows about half of it, blurred.
const MIN_REFLECTION := 0.05
const MIN_FADED_REFLECTION := 0.01
# A non-metal reflects a few percent of the light head-on and more at grazing angles.
const MIN_DIELECTRIC_REFLECTION := 0.01
# Pixels SSR must not touch may differ by at most one 8-bit level.
const MATCH_TOLERANCE := 1.0 / 255.0

var _failures := 0
var _error_logger := ErrorLogger.new()
var _env: Environment
var _camera: Camera3D
var _strips: Array[MeshInstance3D] = []
var _strip_patches: Array[Rect2i] = []
var _panel: MeshInstance3D
var _decal: Decal
var _frame := 0


func _ready() -> void:
	OS.add_logger(_error_logger)
	_build_scene()
	await get_tree().process_frame
	_check(RenderingServer.get_current_rendering_method() == "forward_plus", "SSR needs the Forward+ renderer")
	var size := Vector2i(get_viewport().get_visible_rect().size)
	_check(size.x % 2 == 1 and size.y % 2 == 1, "the viewport has an odd width and height (%d x %d)" % [size.x, size.y])
	var panel_patch := _patch_center(_panel.position)
	var decal_patch := _patch_center(_decal.position)

	var all_off := await _render(false)
	_set_all_matte(true)
	var matte_off := await _render(false)
	_set_all_matte(false)
	var all_on := await _render(true)
	_check_strips(all_on, all_off, "")

	_set_all_matte(true)
	var first_matte_on := await _render(true, 1)
	var matte_on := await _render(true, WARMUP_FRAMES - 1)
	for matte in [[first_matte_on, "on the first frame after the reflective ones"], [matte_on, "on later frames"]]:
		_check_match(matte[0], matte_off, panel_patch, "the glossy transparent panel in front of matte surfaces is unchanged by SSR " + matte[1])
		_check_match(matte[0], matte_off, decal_patch, "the glossy decal on a matte surface is unchanged by SSR " + matte[1])
		_check_match(matte[0], matte_off, Rect2i(Vector2i(), matte_off.get_size()), "a scene without glossy opaque surfaces is unchanged by SSR " + matte[1])

	_strips[0].material_override = _floor_material(GLOSSY_ROUGHNESS)
	_panel.visible = false
	_decal.visible = false
	var first_moving_on := await _render(true, 1)
	var moving_on := await _render(true, WARMUP_FRAMES - 1)
	var moving_off := await _render(false)
	var first_moving := _patch_difference(first_moving_on, moving_off, _strip_patches[0])
	_check(first_moving.x >= MIN_REFLECTION, "the moving glossy strip reflects the wall on the first frame after the matte ones (mean change %.4f, expected at least %.4f)" % [first_moving.x, MIN_REFLECTION])
	var moving := _patch_difference(moving_on, moving_off, _strip_patches[0])
	_check(moving.x >= MIN_REFLECTION, "the moving glossy strip, the only glossy surface, reflects the wall (mean change %.4f, expected at least %.4f)" % [moving.x, MIN_REFLECTION])

	_strips[0].material_override = _floor_material(GLOSSY_ROUGHNESS, 0.0)
	_strips[STRIPS.size() - 1].material_override = _floor_material(GLOSSY_ROUGHNESS, 0.0, 0.0)
	var dielectric_on := await _render(true)
	var dielectric_off := await _render(false)
	var dielectric := _patch_difference(dielectric_on, dielectric_off, _strip_patches[0])
	print("Glossy non-metal strip, mean change from SSR: %.4f" % dielectric.x)
	_check(dielectric.x >= MIN_DIELECTRIC_REFLECTION, "the glossy non-metal strip reflects the wall (mean change %.4f, expected at least %.4f)" % [dielectric.x, MIN_DIELECTRIC_REFLECTION])
	_check_match(dielectric_on, dielectric_off, _strip_patches[STRIPS.size() - 1], "the glossy non-metal strip without specular is unchanged by SSR")

	RenderingServer.environment_set_ssr_half_size(false)
	_set_all_matte(false)
	var full_size_off := await _render(false)
	var full_size_on := await _render(true)
	_check_strips(full_size_on, full_size_off, " with full size SSR")
	RenderingServer.environment_set_ssr_half_size(true)

	_set_all_matte(true)
	var resized_size := Vector2i(size.x - 58, size.y - 54) # Still odd.
	get_window().size = resized_size
	var first_resized_on := await _render(true, 1)
	var resized_on := await _render(true, WARMUP_FRAMES - 1)
	var resized_off := await _render(false)
	_check(first_resized_on.get_size() == resized_size, "the viewport is resized to %d x %d on the first frame (got %d x %d)" % [resized_size.x, resized_size.y, first_resized_on.get_size().x, first_resized_on.get_size().y])
	for resized in [[first_resized_on, "on the first frame"], [resized_on, "on later frames"]]:
		_check_match(resized[0], resized_off, Rect2i(Vector2i(), resized_off.get_size()), "a resized viewport without glossy opaque surfaces is unchanged by SSR " + resized[1])

	OS.remove_logger(_error_logger)
	for error in _error_logger.take_errors():
		_check(false, "the engine logged no error: " + error)
	print("FAILED: %d check(s)" % _failures if _failures > 0 else "PASSED")
	get_tree().quit(1 if _failures > 0 else 0)


# Half a turn about the vertical axis leaves a uniform plane in the same place, but counts as movement.
func _process(_delta: float) -> void:
	_frame += 1
	_strips[0].rotation.y = PI * (_frame % 2)


func _build_scene() -> void:
	_env = Environment.new()
	_env.background_mode = Environment.BG_COLOR
	_env.background_color = Color.BLACK
	_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	_env.ambient_light_color = Color(0.2, 0.2, 0.2)
	_env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var world_environment := WorldEnvironment.new()
	world_environment.environment = _env
	add_child(world_environment)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-60.0, 30.0, 0.0)
	add_child(sun)

	_camera = Camera3D.new()
	_camera.position = Vector3(0.0, 1.5, 4.0)
	add_child(_camera)
	_camera.look_at(Vector3(0.0, 0.5, -1.0))

	var wall_material := StandardMaterial3D.new()
	wall_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	wall_material.albedo_color = Color(1.0, 0.6, 0.2)
	var wall_mesh := QuadMesh.new()
	wall_mesh.size = Vector2(10.0, 4.0)
	_add_mesh(wall_mesh, wall_material, Vector3(0.0, 2.0, -1.5))

	var left := FLOOR_LEFT
	for i in STRIPS.size():
		var width := WIDE_STRIP_WIDTH if i == 0 or i == STRIPS.size() - 1 else NARROW_STRIP_WIDTH
		var strip_mesh := PlaneMesh.new()
		strip_mesh.size = Vector2(width, 6.0)
		_strips.append(_add_mesh(strip_mesh, _floor_material(STRIPS[i][0]), Vector3(left + width * 0.5, 0.0, 1.5)))
		# Sample each strip near its inner edge, where the camera sees the wall reflected.
		var sample_x := left + width - NARROW_STRIP_WIDTH * 0.5 if i == 0 else left + minf(width, NARROW_STRIP_WIDTH) * 0.5
		_strip_patches.append(_patch_center(Vector3(sample_x, 0.0, 1.2)))
		left += width

	var panel_material := StandardMaterial3D.new()
	panel_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	panel_material.albedo_color = Color(0.5, 0.5, 0.5, 0.5)
	panel_material.metallic = 1.0
	panel_material.roughness = GLOSSY_ROUGHNESS
	var panel_mesh := QuadMesh.new()
	panel_mesh.size = Vector2(1.0, 1.0)
	_panel = _add_mesh(panel_mesh, panel_material, Vector3(-1.2, 0.6, 2.0))
	_panel.visible = false

	# A glossy metal decal where the glossy strip reflects the wall.
	_decal = Decal.new()
	_decal.size = Vector3(1.2, 0.5, 1.2)
	_decal.position = Vector3(FLOOR_LEFT + WIDE_STRIP_WIDTH - NARROW_STRIP_WIDTH * 0.5, 0.0, 1.2)
	_decal.texture_albedo = _solid_texture(Color(0.5, 0.5, 0.5, 1.0))
	_decal.texture_orm = _solid_texture(Color(1.0, GLOSSY_ROUGHNESS, 1.0))
	_decal.visible = false
	add_child(_decal)


# Makes every strip matte and shows the glossy panel and decal, or restores the strips and hides them.
func _set_all_matte(matte: bool) -> void:
	for i in STRIPS.size():
		_strips[i].material_override = _floor_material(MATTE_ROUGHNESS if matte else STRIPS[i][0])
	_panel.visible = matte
	_decal.visible = matte


func _solid_texture(color: Color) -> ImageTexture:
	var image := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	image.fill(color)
	return ImageTexture.create_from_image(image)


func _floor_material(roughness: float, metallic := 1.0, specular := 0.5) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.5, 0.5, 0.5)
	material.metallic = metallic
	material.metallic_specular = specular
	material.roughness = roughness
	return material


func _add_mesh(mesh: Mesh, material: Material, position: Vector3) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.position = position
	add_child(instance)
	return instance


func _render(ssr: bool, frames := WARMUP_FRAMES) -> Image:
	_env.ssr_enabled = ssr
	for i in frames:
		await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()


func _patch_center(world_position: Vector3) -> Rect2i:
	var center := Vector2i(_camera.unproject_position(world_position))
	return Rect2i(center - Vector2i(PATCH_SIZE, PATCH_SIZE) / 2, Vector2i(PATCH_SIZE, PATCH_SIZE))


# Returns the mean and the largest absolute channel difference within the rectangle.
func _patch_difference(a: Image, b: Image, rect: Rect2i) -> Vector2:
	var total := 0.0
	var largest := 0.0
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var ca := a.get_pixel(x, y)
			var cb := b.get_pixel(x, y)
			for channel in 3:
				var difference := absf(ca[channel] - cb[channel])
				total += difference
				largest = maxf(largest, difference)
	return Vector2(total / (rect.get_area() * 3), largest)


# Checks that SSR shows on the strips under the roughness cutoff and on no other strip.
func _check_strips(on: Image, off: Image, variant: String) -> void:
	for i in STRIPS.size():
		var roughness: float = STRIPS[i][0]
		var difference := _patch_difference(on, off, _strip_patches[i])
		print("Strip at roughness %.2f%s, mean change from SSR: %.4f" % [roughness, variant, difference.x])
		if not STRIPS[i][1]:
			_check_match(on, off, _strip_patches[i], "the strip at roughness %.2f is unchanged by SSR%s" % [roughness, variant])
		else:
			var minimum := MIN_REFLECTION if roughness == GLOSSY_ROUGHNESS else MIN_FADED_REFLECTION
			_check(difference.x >= minimum, "the strip at roughness %.2f reflects the wall%s (mean change %.4f, expected at least %.4f)" % [roughness, variant, difference.x, minimum])


func _check_match(a: Image, b: Image, rect: Rect2i, description: String) -> void:
	var difference := _patch_difference(a, b, rect)
	_check(difference.y <= MATCH_TOLERANCE, "%s (largest difference %.4f, mean %.5f, expected at most %.4f)" % [description, difference.y, difference.x, MATCH_TOLERANCE])


func _check(condition: bool, description: String) -> bool:
	if not condition:
		_failures += 1
		printerr("FAIL: " + description)
	return condition
