extends Node3D

# End-to-end check that transparent geometry inside a VoxelGI the camera does not see is shaded as if
# that VoxelGI did not exist.
#
# Geometry is paired with every VoxelGI it overlaps, whichever cameras see it, but a view binds only
# the VoxelGIs it culled in. Two VoxelGIs stand side by side, each with a transparent sphere inside:
# - the seen VoxelGI on the left is on the camera's layer.
# - the unseen VoxelGI on the right is on a layer the camera's cull mask leaves out, so its sphere
#   has no bound VoxelGI to read.
# The view still has the seen VoxelGI, so VoxelGI stays enabled for the transparent pass.
# Each render that compares the sphere in the unseen VoxelGI with and without that VoxelGI uses a
# new sphere, created after the VoxelGI is shown or hidden, so the sphere has been paired with it
# from the start or never at all, as in a scene that is loaded that way.
# - SDFGI on: the test renders the scene, then hides the unseen VoxelGI and renders a reference.
#   The sphere in the unseen VoxelGI must match it: it takes SDFGI, like a sphere outside any
#   VoxelGI. SDFGI stays on for both, because turning it off and on again changes the image slightly.
# - SDFGI off: the test renders the reference, then shows the unseen VoxelGI again. The sphere in
#   the unseen VoxelGI must match the reference: it takes no forward GI.
# In both, the sphere in the seen VoxelGI must be unchanged by the other VoxelGI. Two more checks
# show that the main ones mean something: SDFGI must change the sphere in the unseen VoxelGI, and
# the sphere in the seen VoxelGI must change when the seen VoxelGI is hidden as well.
# The test also fails on any error the engine logs.
#
# Run from the repository root with a rendering device (not --headless), using Forward+:
#   bin/godot.linuxbsd.editor.x86_64 --path tests/rendering/voxel_gi_unseen
# The exit code is 0 when every check passes and 1 otherwise.

const ErrorLogger := preload("res://error_logger.gd")

const UNSEEN_LAYER := 2
const UNSEEN_SPHERE_POSITION := Vector3(2.0, 0.6, 0.0)
const SETTLE_FRAMES := 8
const SDFGI_SETTLE_FRAMES := 120 # SDFGI converges over about 30 frames, its cascades take longer.
const PATCH_SIZE := 9
# Pixels that must not change may differ by at most one 8-bit level.
const MATCH_TOLERANCE := 1.0 / 255.0
# VoxelGI and SDFGI must change a sphere clearly for the checks on it to mean anything.
const MIN_GI_CHANGE := 0.02

var _failures := 0
var _error_logger := ErrorLogger.new()
var _env: Environment
var _camera: Camera3D
var _seen_voxel_gi: VoxelGI
var _unseen_voxel_gi: VoxelGI
var _seen_sphere: MeshInstance3D
var _unseen_sphere: MeshInstance3D


func _ready() -> void:
	OS.add_logger(_error_logger)
	_build_scene()
	await get_tree().process_frame
	_check(RenderingServer.get_current_rendering_method() == "forward_plus", "VoxelGI needs the Forward+ renderer")
	var seen_patch := _patch_center(_seen_sphere.position)
	var unseen_patch := _patch_center(_unseen_sphere.position)

	var both_sdfgi := await _render(true)
	_set_unseen_voxel_gi_visible(false)
	var reference_sdfgi := await _render(true)
	var reference := await _render(false)
	_set_unseen_voxel_gi_visible(true)
	var both := await _render(false)
	_seen_voxel_gi.visible = false
	var none := await _render(false)

	var voxel_gi_change := _patch_difference(both, none, seen_patch)
	print("Sphere in the seen VoxelGI, mean change from VoxelGI: %.4f" % voxel_gi_change.x)
	_check(voxel_gi_change.x >= MIN_GI_CHANGE, "VoxelGI lights the transparent sphere in the seen VoxelGI (mean change %.4f, expected at least %.4f)" % [voxel_gi_change.x, MIN_GI_CHANGE])
	var sdfgi_change := _patch_difference(reference_sdfgi, reference, unseen_patch)
	print("Sphere in the unseen VoxelGI, mean change from SDFGI: %.4f" % sdfgi_change.x)
	_check(sdfgi_change.x >= MIN_GI_CHANGE, "SDFGI lights the transparent sphere outside any VoxelGI (mean change %.4f, expected at least %.4f)" % [sdfgi_change.x, MIN_GI_CHANGE])
	_check_match(both, reference, unseen_patch, "the transparent sphere in the VoxelGI the camera does not see is shaded as without that VoxelGI")
	_check_match(both_sdfgi, reference_sdfgi, unseen_patch, "with SDFGI, the transparent sphere in the VoxelGI the camera does not see is shaded as without that VoxelGI")
	_check_match(both, reference, seen_patch, "the transparent sphere in the seen VoxelGI is unchanged by the other VoxelGI")
	_check_match(both_sdfgi, reference_sdfgi, seen_patch, "with SDFGI, the transparent sphere in the seen VoxelGI is unchanged by the other VoxelGI")

	OS.remove_logger(_error_logger)
	for error in _error_logger.take_errors():
		_check(false, "the engine logged no error: " + error)
	print("FAILED: %d check(s)" % _failures if _failures > 0 else "PASSED")
	get_tree().quit(1 if _failures > 0 else 0)


func _build_scene() -> void:
	_env = Environment.new()
	_env.background_mode = Environment.BG_COLOR
	_env.background_color = Color.BLACK
	_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	_env.ambient_light_color = Color(0.6, 0.6, 0.6)
	_env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var world_environment := WorldEnvironment.new()
	world_environment.environment = _env
	add_child(world_environment)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-60.0, 30.0, 0.0)
	add_child(sun)

	_camera = Camera3D.new()
	_camera.position = Vector3(0.0, 2.0, 7.0)
	_camera.cull_mask = 1
	add_child(_camera)
	_camera.look_at(Vector3(0.0, 0.5, 0.0))

	_seen_voxel_gi = _add_voxel_gi(Vector3(-2.0, 0.0, 0.0), 1)
	_seen_sphere = _add_sphere(Vector3(-2.0, 0.6, 0.0))
	_unseen_voxel_gi = _add_voxel_gi(Vector3(2.0, 0.0, 0.0), 1 << (UNSEEN_LAYER - 1))
	_unseen_sphere = _add_sphere(UNSEEN_SPHERE_POSITION)


# Shows or hides the unseen VoxelGI and replaces the sphere in it with a new one.
func _set_unseen_voxel_gi_visible(shown: bool) -> void:
	_unseen_voxel_gi.visible = shown
	_unseen_sphere.free()
	_unseen_sphere = _add_sphere(UNSEEN_SPHERE_POSITION)


# Adds a VoxelGI with a bright floor in it and bakes it.
func _add_voxel_gi(position: Vector3, layers: int) -> VoxelGI:
	var floor_material := StandardMaterial3D.new()
	floor_material.albedo_color = Color(1.0, 0.4, 0.1)
	var floor_mesh := PlaneMesh.new()
	floor_mesh.size = Vector2(3.0, 3.0)
	var floor := _add_mesh(floor_mesh, floor_material, position)
	floor.gi_mode = GeometryInstance3D.GI_MODE_STATIC

	var voxel_gi := VoxelGI.new()
	voxel_gi.size = Vector3(3.6, 3.0, 3.6)
	voxel_gi.position = position + Vector3(0.0, 1.0, 0.0)
	voxel_gi.subdiv = VoxelGI.SUBDIV_64
	voxel_gi.layers = layers
	add_child(voxel_gi)
	voxel_gi.bake()
	return voxel_gi


func _add_sphere(position: Vector3) -> MeshInstance3D:
	var material := StandardMaterial3D.new()
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.albedo_color = Color(1.0, 1.0, 1.0, 0.8)
	var mesh := SphereMesh.new()
	mesh.radius = 0.5
	mesh.height = 1.0
	var sphere := _add_mesh(mesh, material, position)
	sphere.gi_mode = GeometryInstance3D.GI_MODE_DYNAMIC
	return sphere


func _add_mesh(mesh: Mesh, material: Material, position: Vector3) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.position = position
	add_child(instance)
	return instance


func _render(sdfgi: bool) -> Image:
	_env.sdfgi_enabled = sdfgi
	for i in SDFGI_SETTLE_FRAMES if sdfgi else SETTLE_FRAMES:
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


func _check_match(a: Image, b: Image, rect: Rect2i, description: String) -> void:
	var difference := _patch_difference(a, b, rect)
	_check(difference.y <= MATCH_TOLERANCE, "%s (largest difference %.4f, mean %.5f, expected at most %.4f)" % [description, difference.y, difference.x, MATCH_TOLERANCE])


func _check(condition: bool, description: String) -> bool:
	if not condition:
		_failures += 1
		printerr("FAIL: " + description)
	return condition
