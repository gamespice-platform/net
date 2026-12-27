extends "netcode_input_wire.gd"

## [GSNetClock] running in gs-sim ([code]GSSimNetClock[/code]), a section of netcode_demo.gd.


func _test_clock_parity() -> void:
	print("")
	print("[native clock]")
	_check("a server's clock runs in gs-sim", GSNetClock.new(66, true).is_native())
	_check("a subclass of the clock runs in gs-sim", OwnClock.new(66).is_native())
	var clock := GSNetClock.new(66)
	clock.follow_engine_time = false
	var _before: Variant = ClassDB.class_call_static(&"GSSimCalls", &"take")
	ClassDB.class_call_static(&"GSSimCalls", &"set_enabled", true)
	for i in 10:
		var _steps := clock.advance(1.0 / 60.0)
	ClassDB.class_call_static(&"GSSimCalls", &"set_enabled", false)
	var calls: Dictionary = ClassDB.class_call_static(&"GSSimCalls", &"take")
	_check("one native call an advance (%s)" % calls, int(calls.get("GSSimNetClock.advance", 0)) == 10)


class OwnClock extends GSNetClock:
	pass
