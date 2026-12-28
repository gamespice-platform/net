extends "netcode_unchanged_and_lossy_lead.gd"

## Sections of netcode_demo.gd.


## A [Movement] that counts how often each tick is simulated.
class CountedMovement extends Movement:
	var runs: Dictionary = {}

	func _net_simulate(tick: int, delta: float) -> void:
		runs[tick] = int(runs.get(tick, 0)) + 1
		super(tick, delta)


## [b]A reconcile replays only ticks already predicted.[/b] A client that advances its clock and records the tick's input before [method GSNetManager.predict_tick] has a snapshot waiting at that point; the replay must stop at the last tick predicted, or it plays the new one and predict_tick plays it again.
func _test_replay_bound() -> void:
	print("")
	print("[replay stops at the last predicted tick]")
	var straight := _bound_run(&"none")
	for order: StringName in [&"flush first", &"advance first"]:
		var run := _bound_run(order)
		_check("%s: no tick played twice before it was predicted (%d)" % [order, int(run["twice"])],
			int(run["twice"]) == 0 and int(run["replays"]) > 0)
		var apart := (run["position"] as Vector3).distance_to(straight["position"])
		_check("%s: and lands where no snapshot does (%.4f m)" % [order, apart], apart < 0.0001)


## Predicts 60 ticks, some frames two at a time, with a snapshot of a tick predicted three before read every third frame. [param order] is where the clock moves relative to the reconcile.
func _bound_run(order: StringName) -> Dictionary:
	var c := GSNetManager.new()
	c.is_server = false
	c.local_peer_id = 5
	c.auto_tick = false
	c.config_file = ""
	c.service_scope = StringName("bound_%s" % order)
	c.config = GSNetConfig.new()
	c.config.reconcile_once_per_frame = true
	c.config.replay_time_share = 0.0  # a flush held back on wall time would change the counts
	add_child(c)
	var _up := c.setup()
	c.clock.sync_from_server(0, 0.0)
	var body := Node3D.new()
	var identity := GSNetIdentity.new()
	identity.owner_peer_id = 5
	identity.authority = GSNetIdentity.Authority.SHARED
	body.add_child(identity)
	var mover := CountedMovement.new()
	body.add_child(mover)
	identity.entity = body
	identity.behaviours = [mover]
	mover.identity = identity
	mover._bind(c.config)
	add_child(body)
	var _reg := c.registry.register(identity, 40, 0, c.config)
	var replays_before := int(c.predictor.describe()["replays"])
	var states := {}
	var twice := 0
	var t := 0
	for frame in range(40):
		var ticks := 2 if frame % 4 == 3 else 1
		var snapshot := []
		if order != &"none" and frame % 3 == 2 and states.has(t - 3):
			var s := t - 3
			snapshot = [identity, s, {&"position": states[s][0], &"velocity": states[s][1]}, false]
		if order == &"flush first":
			if not snapshot.is_empty():
				c._pending_reconcile[40] = snapshot
			c.flush_reconcile()
		c.clock.tick = t + ticks
		if not snapshot.is_empty() and order == &"advance first":
			c._pending_reconcile[40] = snapshot
		for i in range(ticks):
			var tick := c.clock.tick - (ticks - 1 - i)
			var input := DemoInput.new()
			input.tick = tick
			input.delta = 1.0 / 60.0
			input.move = Vector2(1.0, 0.0) if (tick / 6) % 2 == 0 else Vector2(0.0, 1.0)
			var _pushed := c.local_inputs().push(input)
			c.predict_tick(tick, input)
			if int(mover.runs.get(tick, 0)) != 1:
				twice += 1
			states[tick] = [mover.position, mover.velocity]
		t += ticks
	var out := {"twice": twice, "position": mover.position,
		"replays": int(c.predictor.describe()["replays"]) - replays_before}
	remove_child(body)
	body.free()
	_free_managers([c])
	return out


## [b]Mismatches are counted once per divergent server tick.[/b] The server is a second [Movement] fed the same inputs, snapshotted three ticks behind the client with [param skip] on or off; it is bumped on [param bumps] so the only differences are the ones the test put there.
func _mismatch_run(skip: bool, bumps: Array, dead_from: int = -1, dead_to: int = -1) -> Dictionary:
	var c := GSNetManager.new()
	c.is_server = false
	c.local_peer_id = 5
	c.auto_tick = false
	c.config_file = ""
	c.service_scope = StringName("mm_%s" % skip)
	c.config = GSNetConfig.new()
	c.config.skip_matching_replays = skip
	c.config.reconcile_once_per_frame = true
	c.config.replay_time_share = 0.0  # a flush held back on wall time would change the counts
	add_child(c)
	var _up := c.setup()
	c.clock.sync_from_server(0, 0.0)
	var body := Node3D.new()
	var identity := GSNetIdentity.new()
	identity.owner_peer_id = 5
	identity.authority = GSNetIdentity.Authority.SHARED
	body.add_child(identity)
	var mover := Movement.new()
	body.add_child(mover)
	identity.entity = body
	identity.behaviours = [mover]
	mover.identity = identity
	mover._bind(c.config)
	add_child(body)
	var _reg := c.registry.register(identity, 41, 0, c.config)
	var server := Movement.new()
	var states := {}
	for t in range(1, 81):
		var input := DemoInput.new()
		input.tick = t
		input.delta = 1.0 / 60.0
		input.move = Vector2(1.0, 0.0) if (t / 6) % 2 == 0 else Vector2(0.0, 1.0)
		var _pushed := c.local_inputs().push(input)
		server._net_apply_input(input, t)
		server._net_simulate(t, 1.0 / 60.0)
		if bumps.has(t):
			server.position += Vector3(0.5, 0.0, 0.0)
		states[t] = {&"position": server.position, &"velocity": server.velocity}
		c.clock.tick = t
		mover.predicts = t < dead_from or t > dead_to
		if t > 3:
			c._pending_reconcile[41] = [identity, t - 3, states[t - 3], false]
			c.flush_reconcile()
		c.predict_tick(t, input)
	var out: Dictionary = c.predictor.describe()
	out["apart"] = mover.position.distance_to(server.position)
	server.free()
	remove_child(body)
	body.free()
	_free_managers([c])
	return out


func _test_mismatch_accounting() -> void:
	print("")
	print("[mismatch accounting]")
	var bumps := [20, 35, 50]
	for skip in [false, true]:
		var clean := _mismatch_run(skip, [])
		var total := 0
		for n: int in (clean["mismatches"] as Dictionary).values():
			total += n
		_check("skip %s: a deterministic prediction the server agrees with has 0 mismatches (%d; %d skipped)" % [skip, total, int(clean["skipped"])],
			total == 0 and (not skip or int(clean["skipped"]) > 50))
		var bent := _mismatch_run(skip, bumps)
		var count := 0
		for n: int in (bent["mismatches"] as Dictionary).values():
			count += n
		_check("skip %s: %d server-side divergences report %d (%s)" % [skip, bumps.size(), count, bent["mismatches"]],
			count == (bumps.size() if skip else 0))
	# A player dead through ticks 30-45 (GSNetBehaviour._net_predicts false), knocked aside at 32: one mismatch,
	# the knock. Every reconcile after it until the respawn finds nothing remembered (the dead reconcile dropped
	# it), which is not the prediction failing and is not counted as "(no prediction)".
	var dead := _mismatch_run(true, [32], 30, 45)
	var dead_count := 0
	for n: int in (dead["mismatches"] as Dictionary).values():
		dead_count += n
	var unpredicted := int((dead["no_prediction"] as Dictionary).get(&"unpredicted", 0))
	# Within the wire's rounding of the input (predict_wire_input), as for a player who never died.
	_check("a dead player's reconciles are not mispredictions (%s; %d unpredicted, %.4f m off)" % [dead["mismatches"], unpredicted, float(dead["apart"])],
		dead_count == 1 and unpredicted >= 10 and float(dead["apart"]) < 0.05)


# The unchanged list as the server's core writes it, spelled out here to feed the client's reader.
static func _unchanged_runs(ids: PackedInt32Array) -> PackedInt32Array:
	var out: PackedInt32Array = []
	if ids.is_empty():
		return out
	var sorted := ids.duplicate()
	sorted.sort()
	var start := sorted[0]
	var length := 1
	for i in range(1, sorted.size()):
		var id := sorted[i]
		if id == start + length:
			length += 1
		elif id >= start + length:
			out.append(start)
			out.append(length)
			start = id
			length = 1
	out.append(start)
	out.append(length)
	return out


static func _unchanged_tail_bits(runs: PackedInt32Array) -> int:
	var bits := 8 + _gamma_bits(runs.size() >> 1) + GSNetManager.SNAPSHOT_PART_TRAILER_BITS
	var cursor := 0
	for i in range(0, runs.size(), 2):
		bits += _gamma_bits(runs[i] - cursor) + _gamma_bits(runs[i + 1] - 1)
		cursor = runs[i] + runs[i + 1]
	return bits


static func _write_unchanged_tail(writer: GSNetWriter, runs: PackedInt32Array) -> void:
	writer.write_uint(GSNetManager.UNCHANGED_TAIL_MARK, 8)
	_write_gamma(writer, runs.size() >> 1)
	var cursor := 0
	for i in range(0, runs.size(), 2):
		_write_gamma(writer, runs[i] - cursor)
		_write_gamma(writer, runs[i + 1] - 1)
		cursor = runs[i] + runs[i + 1]


static func _write_gamma(writer: GSNetWriter, value: int) -> void:
	var n := value + 1
	var width := 0
	while (n >> (width + 1)) != 0:
		width += 1
	if width > 0:
		writer.write_bits(0, width)
	for bit in range(width, -1, -1):
		writer.write_bits((n >> bit) & 1, 1)


static func _gamma_bits(value: int) -> int:
	var n := value + 1
	var width := 0
	while (n >> (width + 1)) != 0:
		width += 1
	return 2 * width + 1
