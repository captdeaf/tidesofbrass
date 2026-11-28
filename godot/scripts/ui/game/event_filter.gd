extends RefCounted
## Which events a viewer may see. An event with `private_to` holds hidden
## information for that player only (docs/ARCHITECTURE.md, "Private events").
## TODO: switch to Match.events_for(i, events) once rules-engine ships it.
## Use via: const EventFilter = preload("res://scripts/ui/game/event_filter.gd")


## Events everyone at the table may see (hot-seat screen, HUD log, playback).
static func public(events: Array) -> Array:
	return for_viewer(events, -1)


## Events player `viewer` may see (-1 = nobody's private events).
static func for_viewer(events: Array, viewer: int) -> Array:
	var out := []
	for e in events:
		if e.has("private_to") and int(e["private_to"]) != viewer:
			continue
		out.append(e)
	return out
