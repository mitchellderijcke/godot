extends Node

# End-to-end check that SDFGI and VoxelGI bounce light has the right brightness, with and without
# physical light units.
#
# Each scenario (scenario.gd) floats small 18 % gray Lambertian panels in a scene where GI is the only
# light they receive: the panels are not part of GI, cast no shadow and face away from the light.
# - sun: a light pointing straight down onto a large gray ground plane, under a black sky. A panel
#   facing down must reflect PANEL_ALBEDO * ground radiance, a vertical panel half of that.
# - low_sun: the same with the light 45 degrees above the horizon and only the panel facing down.
# - sky: no geometry, a uniform white sky. Every panel must reflect PANEL_ALBEDO.
# - gradient_sky: no geometry, a sky whose radiance is the height of the view direction (zero below
#   the horizon), so it shows whether GI samples the sky in the right direction.
# - omni, spot, area: a positional light above a panel facing down. The ground is not uniform, so the
#   panel is compared with the directly lit ground under it. That ratio is a fixed geometric factor, so
#   it must be the same with and without physical light units. A black ceiling just above the light
#   shadows the ground if GI traces the light's shadow ray past the light.
# The directional light's transform is scaled on the rendering server, which must not change its light.
#
# The directional light and sky scenarios run at every SDFGI Y scale, and the positional lights also at
# 50 %: the Y scale changes the cell shape, so it must not change the light.
#
# The project uses non-physical light units. After measuring, the test runs itself again in a copy of
# the project, in the user data folder, with physical light units enabled, then checks both.
#
# Run from the repository root with a rendering device (not --headless), using Forward+:
#   bin/godot.linuxbsd.editor.x86_64 --path tests/rendering/gi_radiometry
# The exit code is 0 when every check passes and 1 otherwise.

const Scenario := preload("res://scenario.gd")

const Y_SCALE_100 := Environment.SDFGI_Y_SCALE_100_PERCENT
const SCENARIOS: Array[Array] = [
	["sdfgi", "sun", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["sdfgi", "sun", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_75_PERCENT],
	["sdfgi", "sun", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["sdfgi", "low_sun", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["sdfgi", "low_sun", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_75_PERCENT],
	["sdfgi", "low_sun", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["sdfgi", "sky", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["sdfgi", "sky", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_75_PERCENT],
	["sdfgi", "sky", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["sdfgi", "gradient_sky", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["sdfgi", "gradient_sky", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_75_PERCENT],
	["sdfgi", "gradient_sky", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["sdfgi", "omni", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["sdfgi", "omni", Light3D.BAKE_STATIC, Y_SCALE_100],
	["sdfgi", "spot", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["sdfgi", "spot", Light3D.BAKE_STATIC, Y_SCALE_100],
	["sdfgi", "area", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["sdfgi", "area", Light3D.BAKE_STATIC, Y_SCALE_100],
	["sdfgi", "omni", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["sdfgi", "spot", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["sdfgi", "area", Light3D.BAKE_DYNAMIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["sdfgi", "omni", Light3D.BAKE_STATIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["sdfgi", "spot", Light3D.BAKE_STATIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["sdfgi", "area", Light3D.BAKE_STATIC, Environment.SDFGI_Y_SCALE_50_PERCENT],
	["voxelgi", "sun", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["voxelgi", "omni", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["voxelgi", "spot", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
	["voxelgi", "area", Light3D.BAKE_DYNAMIC, Y_SCALE_100],
]
# Scenario name suffix for each SDFGI Y scale.
const Y_SCALE_SUFFIXES := {
	Environment.SDFGI_Y_SCALE_100_PERCENT: "",
	Environment.SDFGI_Y_SCALE_75_PERCENT: "_y75",
	Environment.SDFGI_Y_SCALE_50_PERCENT: "_y50",
}

# SDFGI against the analytic values. Probe rays are finite samples and probes are interpolated, so a
# single panel gets a margin while opposite panels, the X and Z axes and the mean must match closely.
const SDFGI_PANEL_TOLERANCE := 0.05
const SDFGI_DOWN_TOLERANCE := 0.05
const SDFGI_MEAN_TOLERANCE := 0.03
const OPPOSITE_TOLERANCE := 0.02
const READBACK_TOLERANCE := 0.01
# Physical against non-physical light units: GI must scale like direct light.
const UNITS_TOLERANCE := 0.03
# A positional light at Y scale 50 % against 100 %. The Y scale moves the rows of probes, and a positional
# light lights the ground unevenly, so interpolating between the probes around the panel gives a few
# percent less at 50 % (2.8 % for the omni light, computed from the geometry).
const Y_SCALE_TOLERANCE := 0.08
const OPPOSITE_PANELS := [["+x", "-x"], ["+z", "-z"], ["up", "down"]]

const CHILD_RESULTS_ARG := "--results="
const PHYSICAL_COPY_FILES := ["main.gd", "main.tscn", "scenario.gd"]

var _failures := 0


func _ready() -> void:
	var results_path := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with(CHILD_RESULTS_ARG):
			results_path = arg.trim_prefix(CHILD_RESULTS_ARG)

	var results := await _measure_all()
	if not results_path.is_empty():
		var file := FileAccess.open(results_path, FileAccess.WRITE)
		file.store_string(JSON.stringify(results))
		get_tree().quit(0)
		return

	_check(RenderingServer.get_current_rendering_method() == "forward_plus", "SDFGI needs the Forward+ renderer")
	_check(not ProjectSettings.get_setting("rendering/lights_and_shadows/use_physical_light_units"), "the project must use non-physical light units")
	var physical := _measure_physical()
	_report("non-physical", results)
	_report("physical", physical)
	_check_units("non-physical", results)
	if _check(not physical.is_empty(), "the physical light units run must report results"):
		_check_units("physical", physical)
		_check_physical_matches(results, physical)

	print("FAILED: %d check(s)" % _failures if _failures > 0 else "PASSED")
	get_tree().quit(1 if _failures > 0 else 0)


func _measure_all() -> Dictionary:
	var results := {}
	for spec in SCENARIOS:
		var scenario := Scenario.new(spec[0], spec[1], spec[2], spec[3])
		add_child(scenario)
		results[_scenario_name(spec)] = await scenario.measure()
		scenario.queue_free()
		await get_tree().process_frame
	return results


# Runs this project again with physical light units, from a copy in the user data folder.
func _measure_physical() -> Dictionary:
	var dir := OS.get_user_data_dir().path_join("physical_light_units")
	DirAccess.make_dir_recursive_absolute(dir)
	for file in PHYSICAL_COPY_FILES:
		DirAccess.copy_absolute(ProjectSettings.globalize_path("res://" + file), dir.path_join(file))
	var project := ConfigFile.new()
	project.load("res://project.godot")
	project.set_value("application", "config/name", "GI Radiometry Test (physical light units)")
	project.set_value("rendering", "lights_and_shadows/use_physical_light_units", true)
	project.save(dir.path_join("project.godot"))

	var results_path := dir.path_join("results.json")
	DirAccess.remove_absolute(results_path)
	var args := ["--path", dir, "--rendering-driver", RenderingServer.get_current_rendering_driver_name(), "--", CHILD_RESULTS_ARG + results_path]
	var exit_code := OS.execute(OS.get_executable_path(), args)
	if exit_code != 0 or not FileAccess.file_exists(results_path):
		printerr("The physical light units run failed with exit code %d." % exit_code)
		return {}
	var results = JSON.parse_string(FileAccess.get_file_as_string(results_path))
	return results if results is Dictionary else {}


func _check_units(units: String, results: Dictionary) -> void:
	for suffix in Y_SCALE_SUFFIXES.values():
		_check_sun(units, "sdfgi_sun" + suffix, results["sdfgi_sun" + suffix])
		_check_sun(units, "sdfgi_low_sun" + suffix, results["sdfgi_low_sun" + suffix])
		_check_sky(units, "sdfgi_sky" + suffix, results["sdfgi_sky" + suffix])
		_check_sky(units, "sdfgi_gradient_sky" + suffix, results["sdfgi_gradient_sky" + suffix])
	for light in ["omni", "spot", "area"]:
		for bake in ["", "_static"]:
			var full_scale := "sdfgi_%s%s" % [light, bake]
			var ratio: float = results[full_scale + "_y50"]["down"] / results[full_scale]["down"]
			_check_near(ratio, 1.0, Y_SCALE_TOLERANCE, "%s: %s_y50, panel facing down matches Y scale 100 %%" % [units, full_scale])


func _check_sun(units: String, scenario: String, sun: Dictionary) -> void:
	for panel in sun:
		var tolerance := SDFGI_PANEL_TOLERANCE
		if panel == "readback":
			tolerance = READBACK_TOLERANCE
		elif panel == "down":
			tolerance = SDFGI_DOWN_TOLERANCE
		_check_near(sun[panel], 1.0, tolerance, "%s: %s, panel facing %s" % [units, scenario, panel])
	_check_symmetry(units, scenario, sun)


func _check_sky(units: String, scenario: String, sky: Dictionary) -> void:
	var sum := 0.0
	for panel in sky:
		_check_near(sky[panel], 1.0, SDFGI_PANEL_TOLERANCE, "%s: %s, panel facing %s" % [units, scenario, panel])
		sum += sky[panel]
	_check_near(sum / sky.size(), 1.0, SDFGI_MEAN_TOLERANCE, "%s: %s, mean of all panels" % [units, scenario])
	_check_symmetry(units, scenario, sky)


# Opposite panels must match, and so must the axes the scene treats alike: X and Z always, and Y as
# well when both up and down panels see the same light.
func _check_symmetry(units: String, scenario: String, ratios: Dictionary) -> void:
	for pair in OPPOSITE_PANELS:
		if ratios.has(pair[0]) and ratios.has(pair[1]):
			_check_near(ratios[pair[0]] / ratios[pair[1]], 1.0, OPPOSITE_TOLERANCE, "%s: %s, panels facing %s and %s match" % [units, scenario, pair[0], pair[1]])
	if ratios.has("+x") and ratios.has("+z"):
		var x: float = ratios["+x"] + ratios["-x"]
		var z: float = ratios["+z"] + ratios["-z"]
		_check_near(x / z, 1.0, OPPOSITE_TOLERANCE, "%s: %s, panels facing X and Z match" % [units, scenario])
	if ratios.has("up") and ratios.has("down") and ratios.has("+x"):
		var y: float = ratios["up"] + ratios["down"]
		var x: float = ratios["+x"] + ratios["-x"]
		_check_near(y / x, 1.0, OPPOSITE_TOLERANCE, "%s: %s, panels facing Y and X match" % [units, scenario])


func _check_physical_matches(non_physical: Dictionary, physical: Dictionary) -> void:
	for scenario in non_physical:
		for panel in non_physical[scenario]:
			if panel == "readback":
				continue
			_check_near(physical[scenario][panel] / non_physical[scenario][panel], 1.0, UNITS_TOLERANCE, "%s, panel facing %s: physical light units match non-physical ones" % [scenario, panel])


func _report(units: String, results: Dictionary) -> void:
	print("Ratios to the reference radiance, %s light units:" % units)
	for scenario in results:
		var values := PackedStringArray()
		for panel in results[scenario]:
			values.append("%s %.3f" % [panel, results[scenario][panel]])
		print("  %s: %s" % [scenario, ", ".join(values)])


func _check_near(value: float, expected: float, tolerance: float, description: String) -> bool:
	return _check(absf(value - expected) <= tolerance, "%s (%.4f, expected %.4f +- %.2f)" % [description, value, expected, tolerance])


func _check(condition: bool, description: String) -> bool:
	if not condition:
		_failures += 1
		printerr("FAIL: " + description)
	return condition


static func _scenario_name(spec: Array) -> String:
	var name := "%s_%s" % [spec[0], spec[1]]
	if spec[2] == Light3D.BAKE_STATIC:
		name += "_static"
	return name + Y_SCALE_SUFFIXES[spec[3]]
