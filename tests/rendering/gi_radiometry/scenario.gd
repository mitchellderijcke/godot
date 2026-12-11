extends Node3D

# One radiometry scenario: a light, the geometry GI sees, and small gray test panels that only GI
# lights. measure() renders each view and returns, for each panel, its radiance divided by a
# reference radiance (see main.gd for what each reference means).

const GROUND_ALBEDO := 16.0 / 31.0 + 0.00001 # Exactly representable in SDFGI's 5-bit voxel albedo.
const PANEL_ALBEDO := 0.18
const SDFGI_PANEL_HEIGHT := 4.5 # Above the first row of probes (min cell size 0.4 m * 8 cells).
const VOXEL_GI_PANEL_HEIGHT := 2.0
const POSITIONAL_LIGHT_HEIGHT_ABOVE_PANEL := 2.0
const PANEL_SPACING := 8.0

# Directional light: physical units give a ground radiance of GROUND_ALBEDO * lux / PI,
# non-physical units GROUND_ALBEDO * energy. VoxelGI's values are kept within its dynamic range.
const SDFGI_SUN_LUX := 10.0 * PI
const SDFGI_SUN_ENERGY := 1.0
const VOXEL_GI_SUN_LUX := 4.0 * PI
const VOXEL_GI_SUN_ENERGY := 4.0
const LOW_SUN_ELEVATION := deg_to_rad(45.0)
# The directional light's transform is scaled, which must not change its light.
const SUN_SCALE := Vector3(2, 2, 2)
# A black ceiling above positional lights: the light's shadow ray must stop at the light. It is far
# enough above the light (several cells) to stay out of the shadow ray's soft-shadow range.
const CEILING_HEIGHT_ABOVE_LIGHT := 4.0
# The gradient sky's radiance is max(0, Y) of the view direction.
const GRADIENT_SKY_SHADER := "shader_type sky;\nvoid sky() {\n\tCOLOR = vec3(max(EYEDIR.y, 0.0));\n}\n"
# Positional lights: the lumens give the same direct light as the non-physical energy.
const POSITIONAL_ENERGY := 32.0
const LUMENS_PER_ENERGY := {
	"omni": 4.0 * PI * PI,
	"spot": PI * PI,
	"area": 2.0 * PI * PI,
}

const WARMUP_FRAMES := 300 # GI converges over 30 frames; this leaves time for cascades to settle.
const DIRECT_WARMUP_FRAMES := 10
const SAMPLE_FRAMES := 60
const PATCH_SIZE := 16

var gi := "sdfgi" # "sdfgi" or "voxelgi".
var light := "sun" # "sun", "low_sun", "sky", "gradient_sky", "omni", "spot" or "area".
var bake_mode := Light3D.BAKE_DYNAMIC
var y_scale := Environment.SDFGI_Y_SCALE_100_PERCENT
var physical := false

var _env: Environment
var _voxel_gi: VoxelGI
var _camera: Camera3D
var _light_color_mean := 1.0
var _sun: Light3D
# Each view: name, eye, target, and either `expected` (a reference radiance) or `reference` (the
# name of another view whose radiance, times `factor`, is the reference).
var _views: Array[Dictionary] = []


func _init(p_gi: String, p_light: String, p_bake_mode: Light3D.BakeMode, p_y_scale: Environment.SDFGIYScale) -> void:
	gi = p_gi
	light = p_light
	bake_mode = p_bake_mode
	y_scale = p_y_scale
	physical = ProjectSettings.get_setting("rendering/lights_and_shadows/use_physical_light_units")


func _ready() -> void:
	_add_environment()
	if not _is_sky():
		_add_ground()
	_add_light()
	_add_panels()
	_camera = Camera3D.new()
	_camera.fov = 20
	_camera.near = 0.05
	_camera.far = 5000
	add_child(_camera)
	if gi == "voxelgi":
		_voxel_gi = VoxelGI.new()
		_voxel_gi.size = Vector3(40, 12, 40)
		_voxel_gi.position = Vector3(0, 5.9, 0)
		_voxel_gi.subdiv = VoxelGI.SUBDIV_128
		add_child(_voxel_gi)
		_voxel_gi.bake()
		_voxel_gi.data.dynamic_range = 8.0


func _add_environment() -> void:
	_env = Environment.new()
	_env.background_mode = Environment.BG_COLOR
	# The sky scenario sees a uniform unit radiance in every direction; the others see black.
	_env.background_color = Color.WHITE if light == "sky" else Color.BLACK
	if light == "gradient_sky":
		var shader := Shader.new()
		shader.code = GRADIENT_SKY_SHADER
		var material := ShaderMaterial.new()
		material.shader = shader
		_env.background_mode = Environment.BG_SKY
		_env.background_intensity = 1.0 # Physical light units: 1 nit for a sky color of 1.
		_env.sky = Sky.new()
		_env.sky.sky_material = material
	_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	_env.ambient_light_color = Color.BLACK
	_env.ambient_light_energy = 0.0
	_env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	if gi == "sdfgi":
		_env.sdfgi_enabled = true
		_env.sdfgi_use_occlusion = false
		_env.sdfgi_bounce_feedback = 0.0 # A single bounce keeps the expected values exact.
		_env.sdfgi_y_scale = y_scale
		_env.sdfgi_min_cell_size = 0.4
		_env.sdfgi_cascades = 4
	var world_environment := WorldEnvironment.new()
	world_environment.environment = _env
	add_child(world_environment)


func _add_ground() -> void:
	var plane := PlaneMesh.new()
	plane.size = Vector2(4000, 4000) if gi == "sdfgi" else Vector2(40, 40)
	var ground := MeshInstance3D.new()
	ground.mesh = plane
	ground.gi_mode = GeometryInstance3D.GI_MODE_STATIC
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ground.material_override = _lambert(GROUND_ALBEDO)
	add_child(ground)


func _add_light() -> void:
	var node: Light3D
	match light:
		"sky", "gradient_sky":
			return
		"sun", "low_sun":
			node = DirectionalLight3D.new()
			if physical:
				node.light_intensity_lux = SDFGI_SUN_LUX if gi == "sdfgi" else VOXEL_GI_SUN_LUX
			else:
				node.light_energy = SDFGI_SUN_ENERGY if gi == "sdfgi" else VOXEL_GI_SUN_ENERGY
		"omni":
			node = OmniLight3D.new()
			node.omni_range = 60.0
		"spot":
			node = SpotLight3D.new()
			node.spot_range = 60.0
		"area":
			node = AreaLight3D.new()
			node.area_range = 60.0
	if not _is_sun():
		node.position = Vector3(0, _panel_height() + POSITIONAL_LIGHT_HEIGHT_ABOVE_PANEL, 0)
		if physical:
			node.light_intensity_lumens = POSITIONAL_ENERGY * LUMENS_PER_ENERGY[light]
		else:
			node.light_energy = POSITIONAL_ENERGY
		if gi == "sdfgi":
			_add_ceiling(node.position.y + CEILING_HEIGHT_ABOVE_LIGHT)
	# Pointing straight down, or for the low sun, LOW_SUN_ELEVATION below the horizon towards -Z.
	node.rotation = Vector3(-(LOW_SUN_ELEVATION if light == "low_sun" else PI / 2.0), 0, 0)
	node.shadow_enabled = false
	node.light_bake_mode = bake_mode
	add_child(node)
	if _is_sun():
		_sun = node
	var color := node.light_color.srgb_to_linear()
	if physical:
		color *= node.get_correlated_color().srgb_to_linear()
	_light_color_mean = (color.r + color.g + color.b) / 3.0


func _add_ceiling(height: float) -> void:
	var plane := PlaneMesh.new()
	plane.size = Vector2(40, 40)
	plane.flip_faces = true # Faces down, towards the light.
	var ceiling := MeshInstance3D.new()
	ceiling.mesh = plane
	ceiling.gi_mode = GeometryInstance3D.GI_MODE_STATIC
	ceiling.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ceiling.material_override = _lambert(0.0)
	ceiling.position = Vector3(0, height, 0)
	add_child(ceiling)


func _add_panels() -> void:
	var normals := {}
	match light:
		"sun":
			normals = { "down": Vector3.DOWN, "+x": Vector3.RIGHT, "-x": Vector3.LEFT, "+z": Vector3.BACK, "-z": Vector3.FORWARD }
		"low_sun":
			normals = { "down": Vector3.DOWN }
		"gradient_sky":
			normals = { "up": Vector3.UP, "+x": Vector3.RIGHT, "-x": Vector3.LEFT, "+z": Vector3.BACK, "-z": Vector3.FORWARD }
		"sky":
			normals = { "down": Vector3.DOWN, "up": Vector3.UP, "+x": Vector3.RIGHT, "-x": Vector3.LEFT, "+z": Vector3.BACK, "-z": Vector3.FORWARD }
		_:
			normals = { "down": Vector3.DOWN }
	if gi == "voxelgi":
		normals = { "down": Vector3.DOWN }

	var ground_radiance := GROUND_ALBEDO * _light_color_mean
	if _is_sun():
		if physical:
			ground_radiance *= (SDFGI_SUN_LUX if gi == "sdfgi" else VOXEL_GI_SUN_LUX) / PI
		else:
			ground_radiance *= SDFGI_SUN_ENERGY if gi == "sdfgi" else VOXEL_GI_SUN_ENERGY
		if light == "low_sun":
			ground_radiance *= sin(LOW_SUN_ELEVATION)

	var names := normals.keys()
	for i in names.size():
		var normal: Vector3 = normals[names[i]]
		var center := Vector3(PANEL_SPACING * (i - (names.size() - 1) * 0.5), _panel_height(), 0.0)
		var quad := QuadMesh.new() # Faces +Z.
		quad.size = Vector2(1, 1)
		var panel := MeshInstance3D.new()
		panel.mesh = quad
		# Not part of GI and casting no shadow, so the panels do not change the light they measure.
		panel.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		panel.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		panel.material_override = _lambert(PANEL_ALBEDO)
		add_child(panel)
		panel.global_transform = Transform3D(_basis_facing(normal), center)
		var view := { "name": names[i], "eye": center + normal * 1.5, "target": center }
		match light:
			"sky":
				# A unit radiance from every direction: irradiance PI, reflected radiance albedo.
				view["expected"] = PANEL_ALBEDO
			"gradient_sky":
				# Integrating max(0, Y) times the cosine over the hemisphere gives irradiance 2 * PI / 3
				# facing up and 2 / 3 facing sideways.
				view["expected"] = PANEL_ALBEDO * (2.0 / 3.0 if normal == Vector3.UP else 2.0 / (3.0 * PI))
			"sun", "low_sun":
				# Over an infinite plane, a panel facing down sees only ground, a vertical panel half ground.
				view["expected"] = PANEL_ALBEDO * ground_radiance * (1.0 if normal == Vector3.DOWN else 0.5)
			_:
				# The positional light's ground is not uniform, so the reference is the directly lit
				# ground under the panel: the ratio is a fixed geometric factor, the same in both units.
				view["reference"] = "ground_under_panel"
				view["factor"] = PANEL_ALBEDO
		_views.append(view)

	if _is_sun():
		# Checks the readback against the analytic ground radiance.
		var spot := Vector3(0, 0, -12) if gi == "sdfgi" else Vector3(5, 0, 5)
		_views.append({ "name": "readback", "eye": spot + Vector3(0, 1.5, 0), "target": spot, "expected": ground_radiance, "direct": true })
	elif not _is_sky():
		var spot := Vector3(0, 0, 0)
		_views.append({ "name": "ground_under_panel", "eye": spot + Vector3(0, 1.5, 0), "target": spot, "direct": true })


func measure() -> Dictionary:
	if _sun:
		# Light3D removes the scale from its node's transform, so set a scaled one on the rendering server,
		# after the node has sent its own.
		await get_tree().process_frame
		RenderingServer.instance_set_transform(_sun.get_instance(), _sun.global_transform.scaled_local(SUN_SCALE))
	var radiance := {}
	# Views of direct light only come last, as they turn GI off.
	for view in _views:
		if view.get("direct", false):
			_env.sdfgi_enabled = false
			if _voxel_gi:
				_voxel_gi.visible = false
		_look(view["eye"], view["target"])
		var warmup := DIRECT_WARMUP_FRAMES if view.get("direct", false) else WARMUP_FRAMES
		for i in warmup:
			await get_tree().process_frame
		var sum := 0.0
		for i in SAMPLE_FRAMES:
			await RenderingServer.frame_post_draw
			sum += _center_radiance()
		radiance[view["name"]] = sum / SAMPLE_FRAMES

	var ratios := {}
	for view in _views:
		var reference: float
		if view.has("expected"):
			reference = view["expected"]
		elif view.has("reference"):
			reference = radiance[view["reference"]] * view["factor"]
		else:
			continue
		ratios[view["name"]] = radiance[view["name"]] / reference
	return ratios


func _is_sun() -> bool:
	return light == "sun" or light == "low_sun"


func _is_sky() -> bool:
	return light == "sky" or light == "gradient_sky"

func _panel_height() -> float:
	return SDFGI_PANEL_HEIGHT if gi == "sdfgi" else VOXEL_GI_PANEL_HEIGHT


func _look(eye: Vector3, target: Vector3) -> void:
	var direction := (target - eye).normalized()
	var up := Vector3.UP if absf(direction.y) < 0.9 else Vector3.FORWARD
	_camera.global_transform = Transform3D(Basis.looking_at(direction, up), eye)


func _center_radiance() -> float:
	# The viewport uses HDR 2D, so the image holds linear radiance.
	var image := get_viewport().get_texture().get_image()
	var center := Vector2i(image.get_width() / 2, image.get_height() / 2)
	var sum := 0.0
	for y in range(center.y - PATCH_SIZE / 2, center.y + PATCH_SIZE / 2):
		for x in range(center.x - PATCH_SIZE / 2, center.x + PATCH_SIZE / 2):
			var pixel := image.get_pixel(x, y)
			sum += (pixel.r + pixel.g + pixel.b) / 3.0
	return sum / float(PATCH_SIZE * PATCH_SIZE)


static func _lambert(albedo: float) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(albedo, albedo, albedo).linear_to_srgb()
	material.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
	material.metallic_specular = 0.0
	material.roughness = 1.0
	return material


static func _basis_facing(normal: Vector3) -> Basis:
	var up := Vector3.UP if absf(normal.y) < 0.9 else Vector3.BACK
	var x := up.cross(normal).normalized()
	return Basis(x, normal.cross(x), normal)
