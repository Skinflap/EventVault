extends Node
## EventVault — a decoupled, self-cleaning event bus for Godot 4.
##
## The autoload every non-trivial game grows by hand — but without the three bugs
## the hand-rolled version always ships with:
##
##   1. LEAKED LISTENERS. Connect a node to a global signal, forget to disconnect
##      before it frees, and the next emit calls into a freed instance -> crash.
##      EventVault drops a subscriber the moment its object is gone. No manual
##      disconnect, no "Invalid call on freed instance" ever.
##   2. SILENT TYPOS. emit("palyer_died") on a hand bus is a no-op you discover
##      three levels deep. Declare your channels and a wrong name (or wrong arg
##      count) is a loud error at the emit, not a ghost.
##   3. DOUBLE-FIRE. Accidentally subscribe the same handler twice and it runs
##      twice. Here subscribe is idempotent — one handler, one call.
##
## Plus: once() subscriptions that auto-retire, deterministic priority ordering,
## and re-entrancy safety (a handler may subscribe/unsubscribe mid-emit without
## corrupting the in-flight delivery).
##
## Pure GDScript, no dependencies. Registered as the "EventVault" autoload by the
## plugin; or instance it directly (var bus := EventVault.new()).

## Emitted after every delivered event — a firehose for logging/debugging.
## Not for game logic; subscribe to specific channels for that.
signal event_fired(event: StringName, args: Array)

## When true, emit() / subscribe() on a channel that was never declare()'d is a
## loud push_error and a no-op, and emit() with the wrong arg count is rejected.
## When false (default), any channel is open and arg counts are not checked.
var strict: bool = false

# event -> Array[Dictionary] of {callable, once, priority}, kept priority-sorted.
var _subs: Dictionary = {}
# event -> int expected arg count (-1 = any). Presence means "declared".
var _channels: Dictionary = {}


## Declare a typed channel. argc is the expected number of args per emit
## (-1 = any shape). Declaring is optional unless strict is on, but it documents
## intent and, with strict, turns typos and payload-shape bugs into errors.
func declare(event: StringName, argc: int = -1) -> void:
	_channels[event] = argc


func is_declared(event: StringName) -> bool:
	return _channels.has(event)


## Subscribe callable to event. Idempotent: re-subscribing the same callable
## updates its priority but never creates a second entry (no double-fire).
## Returns the callable so the caller can hold it for unsubscribe().
func subscribe(event: StringName, callable: Callable, priority: int = 0) -> Callable:
	if strict and not _channels.has(event):
		push_error("EventVault: subscribe to undeclared channel '%s' (strict)" % event)
		return callable
	if not _subs.has(event):
		_subs[event] = []
	var list: Array = _subs[event]
	for sub in list:
		if sub.callable == callable:
			sub.priority = priority
			_sort(list)
			return callable
	list.append({"callable": callable, "once": false, "priority": priority})
	_sort(list)
	return callable


## Subscribe for a single delivery; the subscription auto-retires after it fires.
func once(event: StringName, callable: Callable, priority: int = 0) -> Callable:
	subscribe(event, callable, priority)
	if _subs.has(event):
		for sub in _subs[event]:
			if sub.callable == callable:
				sub.once = true
	return callable


## Remove a specific subscription. Returns true if one was removed.
func unsubscribe(event: StringName, callable: Callable) -> bool:
	if not _subs.has(event):
		return false
	var list: Array = _subs[event]
	for i in range(list.size()):
		if list[i].callable == callable:
			list.remove_at(i)
			return true
	return false


## Fire an event synchronously, in priority order (high first). Subscribers whose
## object has been freed are dropped silently — never called. once() subscribers
## are retired after delivery. Returns the number of live handlers notified, or
## -1 if the emit was rejected (strict: undeclared channel or wrong arg count).
func emit(event: StringName, args: Array = []) -> int:
	if strict:
		if not _channels.has(event):
			push_error("EventVault: emit on undeclared channel '%s' (strict)" % event)
			return -1
		var argc: int = _channels[event]
		if argc >= 0 and args.size() != argc:
			push_error("EventVault: '%s' expects %d arg(s), got %d (strict)" % [event, argc, args.size()])
			return -1
	if not _subs.has(event):
		return 0
	# Snapshot so a handler that subscribes/unsubscribes mid-emit can't corrupt
	# this delivery or get called within its own round.
	var snapshot: Array = _subs[event].duplicate()
	var notified := 0
	var to_retire: Array = []
	for sub in snapshot:
		var cb: Callable = sub.callable
		if not cb.is_valid():
			# Object was freed (or method removed) — prune, never call.
			to_retire.append(sub)
			continue
		cb.callv(args)
		notified += 1
		if sub.once:
			to_retire.append(sub)
	if not to_retire.is_empty() and _subs.has(event):
		var live: Array = _subs[event]
		for sub in to_retire:
			live.erase(sub)
	event_fired.emit(event, args)
	return notified


## Like emit(), but deferred to the idle frame (safe to call from physics, _ready
## chains, etc.). Does not return a notified count.
func emit_deferred_event(event: StringName, args: Array = []) -> void:
	call_deferred("emit", event, args)


## Live handler count for an event, after pruning any freed subscribers.
func listener_count(event: StringName) -> int:
	_prune_event(event)
	return _subs[event].size() if _subs.has(event) else 0


## Sweep every channel and drop subscriptions whose object was freed. Returns the
## number dropped. emit() prunes lazily; call this for an eager sweep.
func prune() -> int:
	var dropped := 0
	for event in _subs.keys():
		dropped += _prune_event(event)
	return dropped


## Forget every subscriber on one event.
func clear(event: StringName) -> void:
	_subs.erase(event)


## Forget all subscribers on all events. Declared channels are kept.
func clear_all() -> void:
	_subs.clear()


func _prune_event(event: StringName) -> int:
	if not _subs.has(event):
		return 0
	var list: Array = _subs[event]
	var dropped := 0
	for i in range(list.size() - 1, -1, -1):
		if not list[i].callable.is_valid():
			list.remove_at(i)
			dropped += 1
	return dropped


func _sort(list: Array) -> void:
	list.sort_custom(func(a, b): return a.priority > b.priority)
