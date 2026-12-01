extends RefCounted
## Remembers whether the tutorial was offered on first launch and whether it
## was finished, and the "Show tutorial tips" setting. Stored in the one
## settings file (scripts/ui/common/settings.gd, section "tutorial" and
## gameplay/tutorial_tips); tests point Settings.path at a scratch file.
## Use via: const TutorialPrefs = preload("res://scripts/ui/tutorial/tutorial_prefs.gd")

const Settings = preload("res://scripts/ui/common/settings.gd")


static func get_flag(key: String) -> bool:
	return bool(Settings.get_value("tutorial", key))


static func set_flag(key: String, on: bool = true) -> void:
	Settings.set_value("tutorial", key, on)


## The menu offers the tutorial once, on the first launch.
static func was_offered() -> bool:
	return get_flag("offered")


static func mark_offered() -> void:
	set_flag("offered")


static func mark_finished() -> void:
	set_flag("finished")


## Settings > Gameplay > "Show tutorial tips" (the tutorial's Hide tips /
## Show tutorial tips buttons write it too).
static func tips_shown() -> bool:
	return Settings.tutorial_tips()


static func set_tips_shown(on: bool) -> void:
	Settings.set_value("gameplay", "tutorial_tips", on)
