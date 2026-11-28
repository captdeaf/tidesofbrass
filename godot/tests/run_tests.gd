extends SceneTree
## Headless test runner. Finds every res://tests/unit/test_*.gd, runs each
## test_* method and exits with code 1 if anything failed.
## Every test must end with `return true`, so a test that crashes part-way
## (GDScript has no exceptions) is reported as a failure instead of passing.
## A test file that fails to load or parse, can't be instantiated or has no
## test_* methods also counts as a failure (path printed, exit code 1).
##   godot --headless --path godot -s res://tests/run_tests.gd
## Optional filter:  ... -s res://tests/run_tests.gd -- resolver

# Set once _init() has printed the summary and called quit(). If a script
# error aborts _init() part-way (GDScript has no exceptions), quit() is never
# reached and the SceneTree would idle forever; _process() catches that on the
# first frame and exits with code 1 instead of hanging.
var _finished := false


func _init() -> void:
	var filter := ""
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		filter = args[0]
	var dir := DirAccess.open("res://tests/unit")
	if dir == null:
		push_error("tests/unit not found")
		_finish(1)
		return
	var files := Array(dir.get_files())
	files.sort()
	var total := 0
	var failed := 0
	var broken_files := []
	for f in files:
		if not (f.begins_with("test_") and f.ends_with(".gd")):
			continue
		if filter != "" and not (filter in f):
			continue
		var path: String = "res://tests/unit/" + f
		var suite = _load_suite(path)
		if suite is String:
			broken_files.append(path)
			print("  FAIL  %s :: (file) %s" % [f, suite])
			continue
		var ran := 0
		for meth in suite.get_method_list():
			var name: String = meth["name"]
			if not name.begins_with("test_"):
				continue
			ran += 1
			total += 1
			suite.reset()
			var finished = suite.call(name)
			if finished != true:
				suite.failures.append("did not finish: crashed, or missing `return true` at the end")
			if suite.failures.is_empty():
				print("  ok    %s :: %s" % [f, name])
			else:
				failed += 1
				print("  FAIL  %s :: %s" % [f, name])
				for msg in suite.failures:
					print("        - " + msg)
		if ran == 0:
			broken_files.append(path)
			print("  FAIL  %s :: (file) no test_* methods (parse error?)" % f)
	for path in broken_files:
		print("BROKEN TEST FILE: %s" % path)
	print("\n%d tests, %d failed, %d test files failed to load" % [total, failed + broken_files.size(), broken_files.size()])
	_finish(1 if failed > 0 or not broken_files.is_empty() else 0)


## Returns the instantiated suite, or a String saying why it can't be used.
func _load_suite(path: String):
	var script = load(path)
	if script == null:
		return "failed to load (parse error?)"
	if not (script is GDScript):
		return "not a GDScript"
	if not script.can_instantiate():
		return "can't be instantiated (parse or compile error?)"
	var suite = script.new()
	if suite == null:
		return "new() returned null"
	if not (suite.has_method("reset") and "failures" in suite):
		return "does not extend res://tests/test_case.gd"
	return suite


func _finish(code: int) -> void:
	_finished = true
	quit(code)


func _process(_delta: float) -> bool:
	if not _finished:
		_finished = true
		printerr("run_tests.gd: the runner stopped part-way (script error in a test file or the runner); failing.")
		quit(1)
	return false
