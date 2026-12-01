extends RefCounted
## Remembers (in user://) whether the tutorial was offered on first launch
## and whether it was finished. Tests point `path` at a scratch file.
## Use via: const TutorialPrefs = preload("res://scripts/ui/tutorial/tutorial_prefs.gd")

static var path := "user://tutorial.cfg"


static func _load() -> ConfigFile:
	var cf := ConfigFile.new()
	cf.load(path)   # a missing file just leaves it empty
	return cf


static func get_flag(key: String) -> bool:
	return bool(_load().get_value("tutorial", key, false))


static func set_flag(key: String, on: bool = true) -> void:
	var cf := _load()
	cf.set_value("tutorial", key, on)
	cf.save(path)


## The menu offers the tutorial once, on the first launch.
static func was_offered() -> bool:
	return get_flag("offered")


static func mark_offered() -> void:
	set_flag("offered")


static func mark_finished() -> void:
	set_flag("finished")
