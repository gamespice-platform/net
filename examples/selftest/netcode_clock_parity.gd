extends "netcode_input_wire.gd"

## gs-sim's clock ([code]GSSimNetClock[/code]) against [GSNetClock]'s own script, a section of netcode_demo.gd.

## One random course each: what it stresses, by name.
const CLOCK_COURSES: Array[String] = ["even", "jitter", "stalls", "slow_server", "engine", "settings", "session"]
const CLOCK_FRAMES := 2400


## One client's course, every number the clock gives after every frame. The same [param seed_value] draws the same course.
func _clock_course(kind: String, seed_value: int, native: bool) -> Array[Array]:
	var was := GSNetClock.native
	GSNetClock.native = native
	var clock := GSNetClock.new(66)
	GSNetClock.native = was
	clock.follow_engine_time = kind == "settings"
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var out: Array[Array] = []
	var server := 1000.0
	var wall := 5_000_000
	var stepped := 0
	for frame in CLOCK_FRAMES:
		var delta := 1.0 / 60.0
		if kind == "stalls" and rng.randf() < 0.01:
			delta = rng.randf_range(0.1, 0.9)
		server += delta * (50.0 if kind == "slow_server" else 66.0)
		wall += int(delta * 1000000.0)
		stepped += 1
		if kind == "engine":
			_clock_engine(clock, rng, frame, wall, stepped)
			if rng.randf() < 0.01:
				wall += rng.randi_range(100_000, 900_000)
		_clock_arrivals(clock, rng, kind, frame, int(server))
		if frame % 401 == 400:
			_clock_disturb(clock, rng, kind)
			if kind == "session":
				server += rng.randf_range(-3000.0, 3000.0)
		var steps := clock.advance(delta, 8)
		out.append(_clock_numbers(clock, steps))
	return out


func _clock_engine(clock: GSNetClock, rng: RandomNumberGenerator, frame: int, wall: int, stepped: int) -> void:
	clock.note_engine_frame(frame, wall, stepped, 60, 8)
	if rng.randf() < 0.2:
		clock.note_engine_time(wall + rng.randi_range(0, 400_000), stepped, 60, 8)


func _clock_arrivals(clock: GSNetClock, rng: RandomNumberGenerator, kind: String, frame: int, server: int) -> void:
	if frame % 2 != 0 or rng.randf() < 0.05:
		return
	var late := rng.randi_range(0, 6) if kind == "jitter" else rng.randi_range(0, 1)
	clock.sync_from_server(server - 3 - late, 100.0 + rng.randf_range(-5.0, 5.0 + 20.0 * late))
	if frame > 60 and rng.randf() < 0.8:
		clock.note_input_lead(clock.tick - rng.randi_range(2, 12), rng.randi_range(-3, 6))


## What a game does to a clock from outside: changes a setting, moves the tick, starts again.
func _clock_disturb(clock: GSNetClock, rng: RandomNumberGenerator, kind: String) -> void:
	match kind:
		"settings":
			clock.input_margin_ticks = rng.randi_range(0, 5)
			clock.lead_slack_ticks = rng.randi_range(0, 4)
			clock.adaptive_margin = not clock.adaptive_margin
			clock.pace_hold = not clock.pace_hold
			clock.tick_rate = [60, 64, 66, 100][rng.randi_range(0, 3)]
			clock.tick += rng.randi_range(-3, 3)
		"session":
			if rng.randf() < 0.5:
				clock.reset(rng.randi_range(0, 5000))


func _clock_numbers(clock: GSNetClock, steps: int) -> Array:
	return [steps, clock.tick, clock.describe(), clock.describe_lead(), clock.alpha(), clock.receive_slip(0.3, 0.016),
		clock.render_alpha(0.3, 0.016), clock.server_pace(), clock.lead_error(), clock.is_lead_reported(),
		clock.reported_lead(), clock.lead_reports(), clock.late_lead_reports(), clock.lost_seconds(), clock.lost_count(),
		clock.floor_count(), clock.jitter_ms(), clock.one_way_ticks(), clock.stall_count()]


## The first frame two courses part at, with its numbers, or "" when they never do.
func _clock_parting(script: Array[Array], native: Array[Array]) -> String:
	for i in script.size():
		if script[i] == native[i]:
			continue
		for column in script[i].size():
			if script[i][column] != native[i][column]:
				return "frame %d, column %d: %s against %s" % [i, column, script[i][column], native[i][column]]
	return ""


func _test_clock_parity() -> void:
	print("")
	print("[native clock]")
	if not GSNetClock.new(66).is_native():
		_missing_native("gs-sim's clock", CLOCK_COURSES.size() + 3)
		return
	for kind in CLOCK_COURSES:
		var parting := ""
		for seed_value in 4:
			parting = _clock_parting(_clock_course(kind, 700 + seed_value, false), _clock_course(kind, 700 + seed_value, true))
			if parting != "":
				break
		_check("the native clock gives the script's numbers, course %s %s" % [kind, parting], parting == "")
	_check("a server's clock stays in script", not GSNetClock.new(66, true).is_native())
	_check("a subclass of the clock stays in script", not OwnClock.new(66).is_native())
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
