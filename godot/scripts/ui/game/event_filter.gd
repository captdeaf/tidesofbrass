extends RefCounted
## Which events a viewer may see. An event with `private_to` holds hidden
## information for that player only (docs/ARCHITECTURE.md, "Private events").
## A thin wrapper over the core's single filter, Match.events_for(i, events):
## no privacy rule is decided here.
## Use via: const EventFilter = preload("res://scripts/ui/game/event_filter.gd")


## Events everyone at the table may see (hot-seat screen, HUD log, playback).
static func public(m, events: Array) -> Array:
	return m.events_for(-1, events)


## Events player `viewer` may see (-1 = nobody's private events).
static func for_viewer(m, events: Array, viewer: int) -> Array:
	return m.events_for(viewer, events)
