extends Node

# End-to-end check that SDFGI and VoxelGI bounce light has the right brightness, with and without
# physical light units.
#
# Each scenario (scenario.gd) floats small 18 % gray Lambertian panels in a scene where GI is the only
# light they receive: the panels are not part of GI, cast no shadow and face away from the light.
# - sun: a light pointing straight down onto a large gray ground plane, under a black sky. A panel
#   facing down must reflect PANEL_ALBEDO * ground radiance, a vertical panel half of that.
# - sky: no geometry, a uniform white sky. Every panel must reflect PANEL_ALBEDO.
# - omni, spot, area: a positional light above a panel facing down. The ground is not uniform, so the
#   panel is compared with the directly lit ground under it. That ratio is a fixed geometric factor, so
#   it must be the same with and without physical light units.
#
# The project uses non-physical light units. After measuring, the test runs itself again in a copy of
# the project, in the user data folder, with physical light units enabled, then checks both.
#
# Run from the repository root with a rendering device (not --headless), using Forward+:
#   bin/godot.linuxbsd.editor.x86_64 --path tests/rendering/gi_radiometry
# The exit code is 0 when every check passes and 1 otherwise.

const Scenario := preload("res://scenario.gd")

const SCENARIOS: Array[Array] = [
	["sdfgi", "sun", Light3D.BAKE_DYNAMIC],
	["sdfgi", "sky", Light3D.BAKE_DYNAMIC],
	["sdfgi", "omni", Light3D.BAKE_DYNAMIC],
	["sdfgi", "omni", Light3D.BAKE_STATIC],
	["sdfgi", "spot", Light3D.BAKE_DYNAMIC],
	["sdfgi", "spot", Light3D.BAKE_STATIC],
	["sdfgi", "area", Light3D.BAKE_DYNAMIC],
	["sdfgi", "area", Light3D.BAKE_STATIC],
	["voxelgi", "sun", Light3D.BAKE_DYNAMIC],
	["voxelgi", "omni", Light3D.BAKE_DYNAMIC],
	["voxelgi", "spot", Light3D.BAKE_DYNAMIC],
	["voxelgi", "area", Light3D.BAKE_DYNAMIC],
]

# SDFGI against the analytic values. The probes trace rays more densely around the Z axis, which
# makes panels facing Z about 6 % darker and the others about 3 % brighter, so a single panel
# gets a 10 % margin while opposite panels and the mean must match closely.
const SDFGI_PANEL_TOLERANCE := 0.10
const SDFGI_DOWN_TOLERANCE := 0.05
const SDFGI_MEAN_TOLERANCE := 0.03
const OPPOSITE_TOLERANCE := 0.02
const READBACK_TOLERANCE := 0.01
# Physical against non-physical light units: GI must scale like direct light.
const UNITS_TOLERANCE := 0.03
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
		var scenario := Scenario.new(spec[0], spec[1], spec[2])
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
	var sun: Dictionary = results["sdfgi_sun"]
	_check_near(sun["readback"], 1.0, READBACK_TOLERANCE, "%s: readback of the directly lit ground" % units)
	_check_near(sun["down"], 1.0, SDFGI_DOWN_TOLERANCE, "%s: SDFGI sun, panel facing down" % units)
	for panel in ["+x", "-x", "+z", "-z"]:
		_check_near(sun[panel], 1.0, SDFGI_PANEL_TOLERANCE, "%s: SDFGI sun, panel facing %s" % [units, panel])
	_check_opposite_panels(units, "SDFGI sun", sun)

	var sky: Dictionary = results["sdfgi_sky"]
	var sum := 0.0
	for panel in sky:
		_check_near(sky[panel], 1.0, SDFGI_PANEL_TOLERANCE, "%s: SDFGI sky, panel facing %s" % [units, panel])
		sum += sky[panel]
	_check_near(sum / sky.size(), 1.0, SDFGI_MEAN_TOLERANCE, "%s: SDFGI sky, mean of all panels" % units)
	_check_opposite_panels(units, "SDFGI sky", sky)


func _check_opposite_panels(units: String, scenario: String, ratios: Dictionary) -> void:
	for pair in OPPOSITE_PANELS:
		if ratios.has(pair[0]) and ratios.has(pair[1]):
			_check_near(ratios[pair[0]] / ratios[pair[1]], 1.0, OPPOSITE_TOLERANCE, "%s: %s, panels facing %s and %s match" % [units, scenario, pair[0], pair[1]])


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
	return name
