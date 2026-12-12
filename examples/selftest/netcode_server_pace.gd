extends "netcode_snapshot_threads_and_inputs.gd"

## The clock against a server slower than its rate whose client frame stalls ([member GSNetClock.pace_hold]),
## after [method _check_server_pace]'s steady run.


func _check_server_pace() -> void:
	super()
	_check_stalled_server_pace()


## The owner's Fatal Contact match (2026-12-12, fc-owner-lag-1): a server holding 0.856 of its
## 66 Hz, a one-way delay wandering 9-74 ms and a client frame that stalls 60-240 ms every second or
## two (bodies built lazily, weapon views, GC), the snapshots of a stall read on the first physics
## step after it, before the catch-up steps. Each stall read its window's quickest arrival early by
## the stall, the next window late; the median of three flickered 0.83 to 1.0 and at 1.0 the clock
## ran ahead until it snapped (10 snaps in the owner's log).
func _check_stalled_server_pace() -> void:
	var held := _stalled_paced_run(true)
	_check("against a server at 0.856 with a stalling client frame the clock holds its pace (%.3f, %d of %d windows in 0.84-0.87)"
			% [float(held["pace"]), int(held["in_band"]), int(held["windows"])],
		float(held["pace"]) >= 0.84 and float(held["pace"]) <= 0.87 and int(held["in_band"]) == int(held["windows"]))
	_check("and never snaps in 30 s (%d snaps)" % int(held["snaps"]), int(held["snaps"]) == 0)
	var kept := _pace_across_anchor(true)
	_check("a server's tick jumping (a map change) keeps the pace measured (%.3f, then %.3f)" % [kept.x, kept.y],
		absf(kept.x - 0.75) <= 0.02 and kept.y == kept.x)
	var dropped := _pace_across_anchor(false)
	_check("and with pace_hold off goes back to nominal, as before (%.3f, then %.3f)" % [dropped.x, dropped.y],
		absf(dropped.x - 0.75) <= 0.02 and dropped.y == 1.0)


## 20 s against a server at 0.75 of 60 Hz, then its tick jumping 4000 ahead. Returns the pace before and after the jump.
func _pace_across_anchor(hold: bool) -> Vector2:
	var clock := GSNetClock.new(60)
	clock.follow_engine_time = false
	if "pace_hold" in clock:
		clock.set("pace_hold", hold)
	clock.sync_from_server(100, 20.0)
	var server_at := 100.0
	for f in 1200:
		var _ticks := clock.advance(1.0 / 60.0)
		var before := int(server_at)
		server_at += 0.75
		if int(server_at) == before:
			continue
		clock.sync_from_server(int(server_at), 20.0)
		clock.note_input_lead(clock.tick, clock.tick - int(server_at))
	var measured := clock.server_pace()
	clock.sync_from_server(int(server_at) + 4000, 20.0)
	return Vector2(measured, clock.server_pace())


## 40 s (10 s to measure, 30 s judged) of a hand-driven 66 Hz client against a server at 0.856.
## [param hold] is [member GSNetClock.pace_hold]. Returns the pace at the end, the snaps in the
## judged 30 s, and how many of the once-a-second pace samples in it read 0.84-0.87.
func _stalled_paced_run(hold: bool) -> Dictionary:
	var rate := 66
	var server_rate := 0.856 * float(rate)
	var clock := GSNetClock.new(rate)
	clock.follow_engine_time = false
	if "pace_hold" in clock:
		clock.set("pace_hold", hold)
	var rng := RandomNumberGenerator.new()
	rng.seed = 1212
	var step := 1.0 / float(rate)
	var wall := 0.0
	var delay := 0.04
	var next_tick := 100
	var pending: Array[Vector2] = []  # (arrives at, server tick)
	var sent: Array[Vector2] = []  # (sent at, command tick)
	var next_stall := 1.0
	var snaps_at := 0
	var windows := 0
	var in_band := 0
	var next_sample := 10.0
	clock.sync_from_server(100, 80.0)
	while wall < 40.0:
		var steps := 1
		if wall >= next_stall:
			steps = int(rng.randf_range(0.06, 0.24) / step) + 1
			next_stall = wall + rng.randf_range(1.0, 2.0)
		wall += float(steps) * step
		# The server's snapshots up to now, each after the wandering delay.
		while 100.0 + (wall - 0.0) * server_rate >= float(next_tick):
			var made := float(next_tick - 100) / server_rate
			delay = clampf(delay + rng.randf_range(-0.004, 0.004), 0.009, 0.074)
			pending.append(Vector2(made + delay, float(next_tick)))
			next_tick += 1
		for s in steps:
			var _ticks := clock.advance(step)
			if s == 0:
				# Read on the first step of the frame, before the catch-up steps.
				while not pending.is_empty() and pending[0].x <= wall:
					var snap: Vector2 = pending.pop_front()
					clock.sync_from_server(int(snap.y), 2000.0 * delay)
					var made_at := float(int(snap.y) - 100) / server_rate
					var heard := -1
					while not sent.is_empty() and sent[0].x + delay <= made_at:
						heard = int(sent.pop_front().y)
					if heard >= 0:
						clock.note_input_lead(heard, heard - int(snap.y))
			sent.append(Vector2(wall, float(clock.input_tick())))
		if wall >= 10.0 and snaps_at == 0:
			snaps_at = int(clock.describe()["snaps"]) + 1
		if wall >= next_sample:
			next_sample += 1.0
			windows += 1
			if clock.server_pace() >= 0.84 and clock.server_pace() <= 0.87:
				in_band += 1
	return {"pace": clock.server_pace(), "snaps": int(clock.describe()["snaps"]) + 1 - snaps_at,
		"windows": windows, "in_band": in_band}
