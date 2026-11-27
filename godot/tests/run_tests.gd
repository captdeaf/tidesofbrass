extends SceneTree
## Headless test runner. Finds every res://tests/unit/test_*.gd, runs each
## test_* method and exits with code 1 if anything failed.
## Every test must end with `return true`, so a test that crashes part-way
## (GDScript has no exceptions) is reported as a failure instead of passing.
##   godot --headless --path godot -s res://tests/run_tests.gd
## Optional filter:  ... -s res://tests/run_tests.gd -- resolver


func _init() -> void:
	var filter := ""
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		filter = args[0]
	var dir := DirAccess.open("res://tests/unit")
	if dir == null:
		push_error("tests/unit not found")
		quit(1)
		return
	var files := Array(dir.get_files())
	files.sort()
	var total := 0
	var failed := 0
	for f in files:
		if not (f.begins_with("test_") and f.ends_with(".gd")):
			continue
		if filter != "" and not (filter in f):
			continue
		var script = load("res://tests/unit/" + f)
		var suite = script.new()
		for meth in suite.get_method_list():
			var name: String = meth["name"]
			if not name.begins_with("test_"):
				continue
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
	print("\n%d tests, %d failed" % [total, failed])
	quit(1 if failed > 0 else 0)
