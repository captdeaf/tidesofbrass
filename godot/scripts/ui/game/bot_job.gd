extends RefCounted
## One bot decision (plan, choice answer, shopping or placement) for
## GameController. The bot works on `m`, a copy of the match made on the
## main thread (clone_for(player, rng) except for SHOP, which needs a full
## clone(): see GameController._job_match()), so running it on a WorkerThreadPool task never races with the
## UI reading (or the controller changing) the real match. The controller
## applies `result` to the real match on the main thread.
##
## result per op:
##   PLAN    Array of 3 card ids ("" = drift)       bot.plan(m, player)
##   ANSWER  Dictionary for m.answer_choice()        bot.answer(m, m.choice_for(player))
##   SHOP    Array of market rows bought, in order   bot.shop(m, player) on the clone;
##           read back from the clone's action log (same rng state, so the same
##           rows buy the same cards on the real match)
##   PLACE   [cell, facing] or []                    bot.place(m, player)
##
## Every task started with start() must be collected exactly once with
## collect() (it waits for the task). adopt() collects a still-running task on
## a later frame, for a controller that is leaving the tree.
## Use via: const BotJob = preload("res://scripts/ui/game/bot_job.gd")

const PLAN := "plan"
const ANSWER := "answer"
const SHOP := "shop"
const PLACE := "place"

const REAPER_NAME := "BotJobReaper"

var bot
var m
var player: int
var op: String
var result = null
var task_id := -1        # WorkerThreadPool task, -1 when not running on one
var reported := false    # the controller has seen it finish
## Seconds the bot took (for timing checks).
var seconds := 0.0


func _init(bot_obj, match_clone, i: int, kind: String) -> void:
	bot = bot_obj
	m = match_clone
	player = i
	op = kind


## Run on the WorkerThreadPool.
func start() -> void:
	task_id = WorkerThreadPool.add_task(run, false, "bot %d %s" % [player, op])


func is_done() -> bool:
	return task_id < 0 or WorkerThreadPool.is_task_completed(task_id)


## Wait for the task (if any) and release it. Safe to call twice.
func collect() -> void:
	if task_id >= 0:
		WorkerThreadPool.wait_for_task_completion(task_id)
		task_id = -1


## The work itself (worker thread or main thread). Touches only the clone and
## the bot, which nothing else uses while it runs.
func run() -> void:
	var t0 := Time.get_ticks_usec()
	match op:
		PLAN:
			result = bot.plan(m, player)
		ANSWER:
			var c: Dictionary = m.choice_for(player)
			result = {} if c.is_empty() else bot.answer(m, c)
		SHOP:
			var from: int = m.actions.size()
			bot.shop(m, player)
			var rows := []
			for a in m.actions.slice(from):
				if str(a.get("type", "")) == "buy" and int(a.get("player", -1)) == player:
					rows.append(int(a["row"]))
			result = rows
		PLACE:
			result = bot.place(m, player)
	seconds = (Time.get_ticks_usec() - t0) / 1000000.0


# ---------------------------------------------------------------- orphans

## Make sure the session's reaper node exists under the tree root (added
## deferred: call it when a game starts, long before anyone can leave).
static func ensure_reaper(tree: SceneTree) -> void:
	if tree == null or tree.root == null or tree.root.get_node_or_null(REAPER_NAME) != null:
		return
	var reaper := _Reaper.new()
	reaper.name = REAPER_NAME
	tree.root.add_child.call_deferred(reaper)


## Keep a running job alive and collect it once it finishes, without
## blocking: used when its controller leaves the tree mid-think (menu,
## rematch). The reaper node checks its jobs every frame. When there is no
## working reaper (not added yet, or the tree is being torn down: quitting),
## waits for the job here instead, so no task outlives the scene tree.
static func adopt(job) -> void:
	var tree = Engine.get_main_loop()
	var reaper = null
	if tree is SceneTree and tree.root != null:
		reaper = tree.root.get_node_or_null(REAPER_NAME)
	if reaper == null or not reaper.is_inside_tree() or reaper.closed:
		job.collect()
		return
	reaper.jobs.append(job)
	reaper.set_process(true)


## Jobs the reaper still waits for (tests, diagnostics).
static func orphan_count() -> int:
	var tree = Engine.get_main_loop()
	if not (tree is SceneTree) or tree.root == null:
		return 0
	var reaper = tree.root.get_node_or_null(REAPER_NAME)
	return 0 if reaper == null else reaper.jobs.size()


class _Reaper extends Node:
	var jobs: Array = []
	var closed := false

	func _ready() -> void:
		set_process(not jobs.is_empty())

	func _process(_delta: float) -> void:
		for job in jobs.duplicate():
			if job.is_done():
				job.collect()
				jobs.erase(job)
		if jobs.is_empty():
			set_process(false)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_EXIT_TREE or what == NOTIFICATION_PREDELETE:
			# Leaving the tree only happens when the game quits: wait for
			# the rest now, while scripts still run.
			closed = true
			for job in jobs:
				job.collect()
			jobs.clear()
