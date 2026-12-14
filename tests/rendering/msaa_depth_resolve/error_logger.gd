extends Logger

# Collects every error and warning the engine logs, from any thread.

var _mutex := Mutex.new()
var _errors := PackedStringArray()


func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, _error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
	_mutex.lock()
	_errors.append("%s (%s:%d in %s)" % [rationale if not rationale.is_empty() else code, file, line, function])
	_mutex.unlock()


# Returns the errors logged since the last call and forgets them.
func take_errors() -> PackedStringArray:
	_mutex.lock()
	var errors := _errors
	_errors = PackedStringArray()
	_mutex.unlock()
	return errors
