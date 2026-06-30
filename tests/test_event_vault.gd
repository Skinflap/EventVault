extends SceneTree
## Headless test for EventVault. Run:
##   godot --headless --path . -s tests/test_event_vault.gd
## Exits 0 on all-pass, 1 on any failure.
##
## Delivery contract: emit(event, [a, b]) calls each handler as handler(a, b) —
## the array is spread into positional args, exactly like a Godot signal carrying
## parameters. declare(event, argc) validates that arity.

var _failures := 0
var _buses: Array = []

func _check(cond: bool, label: String) -> void:
	if cond:
		print("  ok   ", label)
	else:
		_failures += 1
		print("  FAIL ", label)


func _make() -> Object:
	var EventVault := load("res://addons/event_vault/event_vault.gd")
	var bus = EventVault.new()
	_buses.append(bus)
	return bus


# A listener we can deliberately free() to prove freed-target pruning. Extends
# Object (not RefCounted) so free() actually destroys it. Optional params absorb
# 0-, 1-, or 2-arg emits.
class Listener:
	extends Object
	var hits := 0
	var a0 = null
	var a1 = null
	func handle(x = null, y = null, _z = null) -> void:
		hits += 1
		a0 = x
		a1 = y


func _initialize() -> void:
	# --- 1. basic subscribe + emit delivers payload (spread positionally) ---
	var bus = _make()
	var l1 = Listener.new()
	bus.subscribe("ping", Callable(l1, "handle"))
	var n = bus.emit("ping", [42])
	_check(n == 1, "emit notifies the one subscriber")
	_check(l1.hits == 1 and l1.a0 == 42, "handler ran once with the payload")

	# --- 2. idempotent subscribe: no double-fire ---
	bus.subscribe("ping", Callable(l1, "handle"))
	bus.subscribe("ping", Callable(l1, "handle"))
	_check(bus.listener_count("ping") == 1, "re-subscribing same callable is idempotent")
	bus.emit("ping", [7])
	_check(l1.hits == 2, "still exactly one call after duplicate subscribes")

	# --- 3. THE headline: a freed listener is dropped, never called, no crash ---
	bus = _make()
	var doomed = Listener.new()
	var survivor = Listener.new()
	bus.subscribe("tick", Callable(doomed, "handle"))
	bus.subscribe("tick", Callable(survivor, "handle"))
	_check(bus.listener_count("tick") == 2, "two live subscribers")
	doomed.free()
	var notified = bus.emit("tick", [])   # must not crash on the freed object
	_check(notified == 1, "freed listener auto-dropped; only the survivor fired")
	_check(survivor.hits == 1, "survivor still received the event")
	_check(bus.listener_count("tick") == 1, "freed subscriber pruned from the registry")

	# --- 4. once(): fires exactly once, then retires ---
	bus = _make()
	var oncer = Listener.new()
	bus.once("boom", Callable(oncer, "handle"))
	bus.emit("boom", [])
	bus.emit("boom", [])
	bus.emit("boom", [])
	_check(oncer.hits == 1, "once() handler fired exactly once across three emits")
	_check(bus.listener_count("boom") == 0, "once() subscription retired after firing")

	# --- 5. unsubscribe stops delivery ---
	bus = _make()
	var u = Listener.new()
	var cb = bus.subscribe("ev", Callable(u, "handle"))
	bus.emit("ev", [])
	_check(bus.unsubscribe("ev", cb), "unsubscribe reports removal")
	bus.emit("ev", [])
	_check(u.hits == 1, "no delivery after unsubscribe")
	_check(not bus.unsubscribe("ev", cb), "unsubscribe of an absent callable is false")

	# --- 6. priority order: higher priority delivered first ---
	bus = _make()
	var order: Array = []
	bus.subscribe("seq", func(): order.append("low"), -5)
	bus.subscribe("seq", func(): order.append("high"), 10)
	bus.subscribe("seq", func(): order.append("mid"), 0)
	bus.emit("seq", [])
	_check(order == ["high", "mid", "low"], "handlers run high-to-low priority")

	# --- 7. re-entrancy: a handler subscribing mid-emit is NOT called this round ---
	bus = _make()
	var reentry = {"late_called": false, "added": false}
	bus.subscribe("re", func():
		if not reentry["added"]:
			reentry["added"] = true
			bus.subscribe("re", func(): reentry["late_called"] = true))
	bus.emit("re", [])
	_check(not reentry["late_called"], "mid-emit subscriber not delivered within its own round")
	bus.emit("re", [])
	_check(reentry["late_called"], "mid-emit subscriber IS delivered on the next emit")

	# --- 8. strict mode: undeclared channel and wrong arg count are rejected ---
	bus = _make()
	bus.strict = true
	bus.declare("hit", 2)
	var s = Listener.new()
	bus.subscribe("hit", Callable(s, "handle"))
	_check(bus.emit("hit", [1, 2]) == 1, "strict: correct arg count delivers")
	_check(s.a0 == 1 and s.a1 == 2, "strict: payload spread to handler params")
	# The next two intentionally trip push_error (the loud-failure feature); the
	# ERROR lines they print are the test passing, not failing.
	_check(bus.emit("hit", [1]) == -1, "strict: wrong arg count rejected (-1)")
	_check(bus.emit("ghost", []) == -1, "strict: undeclared channel rejected (-1)")
	_check(s.hits == 1, "strict: rejected emits never reached the handler")

	# --- 9. non-strict default: any channel is open ---
	bus = _make()
	var open_l = Listener.new()
	bus.subscribe("whatever", Callable(open_l, "handle"))
	_check(bus.emit("whatever", [1, 2]) == 1, "non-strict: undeclared channel just works")

	# --- 10. prune() eager sweep + clear_all ---
	bus = _make()
	var a = Listener.new()
	var b = Listener.new()
	bus.subscribe("x", Callable(a, "handle"))
	bus.subscribe("y", Callable(b, "handle"))
	a.free()
	_check(bus.prune() == 1, "prune() drops exactly the one freed subscriber")
	bus.clear_all()
	_check(bus.listener_count("y") == 0, "clear_all() forgets every subscriber")

	# cleanup
	for obj in [l1, survivor, oncer, u, s, open_l, b]:
		if is_instance_valid(obj):
			obj.free()
	for bus_obj in _buses:
		if is_instance_valid(bus_obj):
			bus_obj.free()

	print("")
	if _failures == 0:
		print("ALL PASS")
		quit(0)
	else:
		print("FAILURES: ", _failures)
		quit(1)
