extends "netcode_clock_jitter.gd"

## Sections of netcode_demo.gd: the client snapshot batches, each against the script path.

## Checks a section left out because the native library is not loaded; the demo counts them so the total still adds up.
var _skipped_checks := 0


func _test_snapshot_batches() -> void:
	_interest_nan({"tick": 0, "config": GSNetConfig.new()})
	_test_read_fields()
	_unchanged_batch_parity()
	_snapshot_batch_parity()
	_hook_skip_parity()


## What one run of [method _unchanged_batch_parity] leaves behind: the interpolator's answer for each
## entity at a spread of ticks, and every entity's applied position.
func _unchanged_batch_run(batch: bool, native: bool) -> Dictionary:
	const ENTITIES := 12
	var rig := _unchanged_rig(ENTITIES)
	var fresh := rig.fresh
	fresh.config.batch_unchanged = batch
	fresh.config.sim_interp = native
	# The adaptive buffer sizes from wall-clock arrival gaps (GSNetInterpolator.note_arrival): a
	# hitch between two deliveries on a busy box moved one run's render tick, not its tracks.
	fresh.config.adaptive_interpolation = false
	fresh.interpolator = GSNetInterpolator.new(fresh.config)
	for i in ENTITIES:
		rig.on_server[i].position = Vector3(1.0 + i, 0, 0)
	rig.deliver(3)
	# Entities 0 and 5 move, the rest repeat; then a tick where only 5 moves, a tick with nothing
	# moving, and one that arrives after a newer one (applied by neither).
	rig.on_server[0].position = Vector3(50, 0, 0)
	rig.on_server[5].position = Vector3(-8, 1, 0)
	rig.deliver(6)
	rig.on_server[5].position = Vector3(-9, 2, 0)
	rig.deliver(9)
	rig.deliver(12)
	var out := {"native": fresh.interpolator.is_native(), "delay": fresh.interpolator.delay_ticks(), "samples": [], "applied": [], "last": []}
	for i in ENTITIES:
		var net_id: int = rig.on_fresh[i].identity.net_id
		for t in [3.0, 4.5, 6.0, 7.5, 9.0, 10.5, 12.0, 13.0]:
			(out["samples"] as Array).append(fresh.interpolator.sample(net_id, t))
		(out["applied"] as Array).append(rig.on_fresh[i].position)
		(out["last"] as Array).append(rig.on_fresh[i].last_applied)
	rig.host.stop()
	rig.fresh.stop()
	rig.legacy.stop()
	for m in [rig.host, rig.fresh, rig.legacy]:
		remove_child(m)
		(m as GSNetManager).free()
	return out


## [b]Repeating an unchanged entity's newest sample is the same as pushing it again.[/b]
## [member GSNetConfig.batch_unchanged] on and off, in the script interpolator and the native
## one: the same samples, positions and hook ticks.
func _unchanged_batch_parity() -> void:
	var reference := _unchanged_batch_run(false, false)
	for native in [false, true]:
		for batch in [false, true]:
			if not native and not batch:
				continue
			var got := _unchanged_batch_run(batch, native)
			var label := "%s interpolator, batch %s" % ["native" if native else "script", batch]
			if native and not got["native"]:
				_missing_native("native interpolator (%s)" % label, 1)
				continue
			_check("unchanged batch parity: %s draws what one push each draws" % label,
				got["samples"] == reference["samples"] and got["applied"] == reference["applied"]
					and got["last"] == reference["last"] and got["delay"] == reference["delay"])


## What one run of [method _snapshot_batch_parity] leaves behind.
func _snapshot_batch_run(batch: bool, native := true, tracks_only := true, teleport := 0.0) -> Dictionary:
	const ENTITIES := 12
	var rig := _unchanged_rig(ENTITIES)
	var fresh := rig.fresh
	fresh.config.snapshot_batch = batch
	fresh.config.sim_interp = native
	fresh.config.sim_interp_tracks_only = tracks_only
	fresh.config.teleport_distance = teleport
	fresh.config.teleport_property = &"position"
	# The adaptive buffer sizes from wall-clock arrival gaps (GSNetInterpolator.note_arrival): a
	# hitch between two deliveries on a busy box moved one run's render tick, not its tracks.
	fresh.config.adaptive_interpolation = false
	fresh.interpolator = GSNetInterpolator.new(fresh.config)
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var tick := 3
	for round_index in 14:
		for i in ENTITIES:
			# About half the entities move each snapshot, the rest repeat.
			if round_index == 0 or rng.randf() < 0.5:
				rig.on_server[i].position = Vector3(rng.randf_range(-50, 50), rng.randf_range(-5, 5), rng.randf_range(-50, 50))
		rig.deliver(tick)
		if round_index == 6:
			# One that arrives after a newer one, applied by neither.
			rig.deliver(tick - 3)
		tick += 3
	var held: int = fresh.interpolator.snapshot_batch.size() if fresh.interpolator.snapshot_batch != null else 0
	var out := {"delay": fresh.interpolator.delay_ticks(), "held": held, "native_only": fresh.interpolator._native_only, "samples": [], "applied": [], "last": [], "baseline": [], "newest": [], "reads": [], "track": []}
	for i in ENTITIES:
		var behaviour = rig.on_fresh[i]
		var net_id: int = behaviour.identity.net_id
		for t in [3.0, 4.5, 10.0, 21.5, 30.0, 41.0, 44.0]:
			(out["samples"] as Array).append(fresh.interpolator.sample(net_id, t))
		(out["applied"] as Array).append(behaviour.position)
		(out["last"] as Array).append(behaviour.last_applied)
		(out["baseline"] as Array).append(behaviour._baseline.duplicate())
		(out["newest"] as Array).append(fresh.interpolator.newest_tick(net_id))
		for sample: Dictionary in fresh.interpolator.track_samples(net_id):
			(out["track"] as Array).append([sample["tick"], sample["values"]])
		# The reads that do not draw, with and without a teleport cut, at and between samples.
		for t in [2.0, 3.0, 4.5, 10.0, 21.5, 30.0, 41.0, 44.0, 50.0]:
			var bracket := fresh.interpolator.bracket_at(t)
			for cut in [0.0, 30.0]:
				(out["reads"] as Array).append([
					fresh.interpolator.value_at(net_id, &"position", t, cut),
					fresh.interpolator.value_between(net_id, &"position", bracket.x, bracket.y, t, cut),
					fresh.interpolator.value_between(net_id, &"position", bracket.x - 3, bracket.y, t, cut),
					fresh.interpolator.value_at(net_id, &"missing", t, cut),
				])
	rig.host.stop()
	rig.fresh.stop()
	rig.legacy.stop()
	for m in [rig.host, rig.fresh, rig.legacy]:
		remove_child(m)
		(m as GSNetManager).free()
	return out


## [b]Decoding a whole snapshot in one native call changes nothing.[/b]
## [member GSNetConfig.snapshot_batch] on and off over random snapshots: the same samples,
## positions, baselines, tracks and hook ticks, the batch holding every entity by the end.
func _snapshot_batch_parity() -> void:
	var reference := _snapshot_batch_run(false)
	var got := _snapshot_batch_run(true)
	if int(got["held"]) == 0 and not ClassDB.class_exists(GSNetSnapshotBatch.CLASS):
		# 18 here, and the rig check of each of the two runs below that never start.
		_missing_native("snapshot batch parity", 20)
		# It counts its own checks as skipped; returning before it left them unaccounted.
		_teleport_cut_parity(got)
		return
	_check("snapshot batch parity: the batch holds the entities (%d of 12)" % got["held"],
		int(got["held"]) == 12 and int(reference["held"]) == 0)
	for key in ["delay", "samples", "applied", "last", "baseline", "newest", "reads", "track"]:
		_check("snapshot batch parity: %s match the script path" % key, got[key] == reference[key])
	# The library holding the only tracks against the whole script path (no native interpolator)
	# and against the native one mirrored by GDScript tracks.
	var script_only := _snapshot_batch_run(false, false)
	var mirrored := _snapshot_batch_run(true, true, false)
	_check("native-only tracks: the batch run keeps no GDScript track", bool(got["native_only"]) and not bool(mirrored["native_only"]))
	for key in ["delay", "samples", "applied", "last", "baseline", "newest", "reads", "track"]:
		_check("native-only tracks: %s match the script interpolator and the mirrored one" % key,
			got[key] == script_only[key] and got[key] == mirrored[key])
	_teleport_cut_parity(got)


## [b]A respawn is cut whoever pushes the sample.[/b] The runs of [method _snapshot_batch_parity] again with [member GSNetConfig.teleport_distance] on:
## the batch draws the tracks the script interpolator draws, which are not those of [param uncut].
func _teleport_cut_parity(uncut: Dictionary) -> void:
	if not ClassDB.class_has_method(GSNetInterpolator.NATIVE_CLASS, &"set_teleport_cut"):
		# 3 here, and the rig check of each of the three runs below.
		_missing_native("teleport cut in the snapshot batch", 6)
		return
	var script_only := _snapshot_batch_run(false, false, true, 30.0)
	var got := _snapshot_batch_run(true, true, true, 30.0)
	var mirrored := _snapshot_batch_run(true, true, false, 30.0)
	_check("teleport cut: a jump past the distance changes the tracks", script_only["track"] != uncut["track"])
	for key in ["samples", "track"]:
		_check("teleport cut: %s of the batch match the script interpolator and the mirrored one" % key,
			got[key] == script_only[key] and got[key] == mirrored[key])


## What one run of [method _hook_skip_parity] leaves behind: the client's state, the game's own copy of it, and how often the hook ran.
func _hook_skip_run(skip: bool, batch: bool, every: bool) -> Dictionary:
	const ENTITIES := 10
	var rig := _unchanged_rig(ENTITIES)
	var fresh := rig.fresh
	fresh.config.skip_unchanged_state_applied = skip
	fresh.config.snapshot_batch = batch
	fresh.config.sim_interp = batch
	fresh.config.adaptive_interpolation = false
	fresh.interpolator = GSNetInterpolator.new(fresh.config)
	for behaviour in rig.on_fresh:
		# A game's hook: copy the replicated values into a simulation of its own.
		behaviour.state_applied_every_snapshot = every
		behaviour.keeps_own_state = true
	var rng := RandomNumberGenerator.new()
	rng.seed = 777
	var tick := 3
	for round_index in 15:
		for i in ENTITIES:
			# A third move each snapshot; every fourth snapshot nothing moves (the unchanged tail alone).
			# The last moves one at least, for last_changed.
			if round_index == 0 or (round_index == 14 and i == 0) or (round_index % 4 != 3 and rng.randf() < 0.33):
				rig.on_server[i].position = Vector3(rng.randf_range(-40, 40), 0, rng.randf_range(-40, 40))
				rig.on_server[i].velocity = Vector3(rng.randf_range(-3, 3), 0, 0)
		rig.deliver(tick)
		tick += 3
	var snapshot_batch := fresh.interpolator.snapshot_batch
	var out := {
		"held": snapshot_batch.size() if snapshot_batch != null else 0,
		"skipped": snapshot_batch.hooks_skipped() if snapshot_batch != null else 0,
		"changed": snapshot_batch.last_changed().size() if snapshot_batch != null else 0,
		"calls": 0, "state": [],
	}
	for behaviour in rig.on_fresh:
		out["calls"] = int(out["calls"]) + int(behaviour.applied)
		(out["state"] as Array).append([behaviour.position, behaviour.velocity, behaviour._sim_position,
			behaviour._sim_velocity, behaviour._baseline.duplicate(), behaviour._read_tick,
			fresh.interpolator.sample(behaviour.identity.net_id, 30.0)])
	rig.host.stop()
	rig.fresh.stop()
	rig.legacy.stop()
	for m in [rig.host, rig.fresh, rig.legacy]:
		remove_child(m)
		(m as GSNetManager).free()
	return out


## Skipping [code]_net_state_applied[/code] for an unchanged behaviour changes no state: [member GSNetConfig.skip_unchanged_state_applied]
## on and off, script path and native batch, give the same properties, hook copies, baselines and samples with fewer hook
## calls; [member GSNetBehaviour.state_applied_every_snapshot] keeps every call.
func _hook_skip_parity() -> void:
	for batch in [false, true]:
		var label := "native batch" if batch else "script path"
		var off := _hook_skip_run(false, batch, false)
		var on := _hook_skip_run(true, batch, false)
		var every := _hook_skip_run(true, batch, true)
		_check("hook skip parity (%s): the same final state with the skip on and off" % label,
			on["state"] == off["state"] and every["state"] == off["state"])
		_check("hook skip (%s): fewer hook calls with the skip on (%d of %d)" % [label, on["calls"], off["calls"]],
			int(on["calls"]) > 0 and int(on["calls"]) < int(off["calls"]))
		_check("hook skip (%s): the opt-in keeps a call per snapshot (%d of %d)" % [label, every["calls"], off["calls"]],
			every["calls"] == off["calls"])
		if not batch:
			continue
		if int(on["held"]) == 0 and not ClassDB.class_exists(GSNetSnapshotBatch.CLASS):
			_missing_native("hook skip: the native batch's skip count", 1)
			continue
		_check("hook skip: the native batch saved calls (%d) and listed what changed (%d), none without the skip" % [on["skipped"], on["changed"]],
			int(on["skipped"]) > 0 and int(on["changed"]) > 0 and int(off["skipped"]) == 0 and int(every["skipped"]) == 0)


## [member GSNetConfig.native_predict]: gs-sim's predictor and the script one, fed the same inputs and snapshots while the
## server overrules now and then, show the same position and offset at every step and count the same things.
func _test_native_predict(skip: bool) -> void:
	print("")
	print("[native prediction%s]" % (", matching replays skipped" if skip else ""))
	if not ClassDB.class_exists(&"GSSimPredictor"):
		_missing_native("native prediction parity", 4)
		return
	const TICKS := 96
	const LEAD := 6
	var host := _bare_manager(true, 1)
	host.name = "PredictServer"
	host.service_scope = &"predict_server"
	host.config.tick_rate = 60
	host.config.snapshot_rate = 60
	add_child(host)
	var guests := _skip_guests(LEAD, 2)
	for g in guests.size():
		guests[g].config.skip_matching_replays = skip
		guests[g].config.native_predict = g == 1
	var _a := host.setup()
	var wire: Array[PackedByteArray] = []
	host.send_fn = func(_peer: int, payload: PackedByteArray, d: int) -> void:
		if d == GSNetMessage.Delivery.UNRELIABLE:
			wire.append(payload)
	var _c := host.start()
	host.add_peer(2)
	host.spawner.register_factory(&"player", _build_player)
	var on_server: GSNetIdentity = host.spawner.spawn(&"player", 2, Transform3D.IDENTITY, 0).value
	var moving := _skip_mirrors(guests, on_server, false)
	# A correction is measured off the node, so the mirrors must move theirs.
	for movement in moving:
		movement.moves_body = true

	var apart := 0
	var eased := 0
	for s in range(1, TICKS + 1):
		_native_predict_step(host, guests, s, s + LEAD)
		for payload in wire:
			for guest in guests:
				guest.clock.tick = s + LEAD
				var _r := guest.receive_snapshot(payload)
				guest.flush_reconcile()
				var _ack := host.receive_ack_payload(2, guest.encode_ack())
		wire.clear()
		var offset := guests[0].predictor.visual_offset(on_server.net_id)
		eased += int(offset != Vector3.ZERO)
		if moving[0].position != moving[1].position or offset != guests[1].predictor.visual_offset(on_server.net_id):
			apart += 1

	_check("one predictor is the script's, the other gs-sim's", guests[0].predictor._native == null and guests[1].predictor._native != null)
	_check("the same position and offset at every step (%d of %d apart)" % [apart, TICKS], apart == 0)
	var script_says := guests[0].predictor.describe()
	var native_says := guests[1].predictor.describe()
	_check("the same counters (%s | %s)" % [script_says, native_says], script_says == native_says)
	_check("the server's overrules were corrected and eased (%d steps)" % eased, int(script_says["corrections"]) > 0 and eased > 0)
	_free_managers([host] + guests)


func _native_predict_step(host: GSNetManager, guests: Array[GSNetManager], s: int, c: int) -> void:
	var move := Vector2(1.0, 0.0) if (s / 8) % 2 == 0 else Vector2(0.0, 1.0)
	for guest in guests:
		var input := DemoInput.new()
		input.tick = c
		input.delta = 1.0 / 60.0
		input.move = move
		guest.predictor.fixed_now_ms = 1000 + s * 16
		var _p := guest.local_inputs().push(input)
		guest.predictor.predict(guest.registry.predicted(), c, 1.0 / 60.0, input)
	var copy := DemoInput.new()
	copy.tick = c
	copy.delta = 1.0 / 60.0
	copy.move = move if s % 16 != 0 else Vector2(-1.0, 0.0)
	var _q := host.input_buffer_for(2).push(copy)
	host.server_tick(s)


## [b]A body read by its layout is what the single reads give.[/b] Every kind [method GSNetReader.read_fields] has, whole and cut at every byte,
## in script and in gs-sim.
func _test_read_fields() -> void:
	const F := GSNetReader.Field
	var layout := PackedFloat64Array([
		F.UINT, 12, 0, 0, F.BOOL, 0, 0, 0, F.VARINT, 0, -1, 0, F.SVARINT, 0, 0, 0,
		F.FLOAT_RANGE, 8, 0, 63.75, F.FLOAT32, 0, 0, 0, F.VEC3_RANGE, 20, -4096, 4096, F.VEC3_F32, 0, 0, 0,
		F.STRING, 32, 0, 0, F.ANGLE, 12, 0, 0, F.QUATERNION, 9, 0, 0,
		F.LIST, 2, 8, 0, F.VARINT, 0, 0, 0, F.SVARINT, 0, 0, 0,
		F.MAP, 0, 8, 0, F.STRING, 16, 0, 0, F.FLOAT32, 0, 0, 0,
		F.OPTIONAL, 8, 0, 0, F.VARINT, 0, 0, 0,
	])
	var names := PackedStringArray([
		"uint", "bool", "varint", "svarint", "range", "f32", "vec3", "vec3_f32", "string", "angle", "quat",
		"list", "a", "b", "map", "key", "value", "", "tail",
	])
	var w := GSNetWriter.new()
	w.write_uint(3001, 12)
	w.write_bool(true)
	w.write_varint(701)
	w.write_svarint(-90)
	w.write_float_range(12.5, 0.0, 63.75, 8)
	w.write_float32(0.1)
	w.write_vector3_range(Vector3(1.25, -300.5, 4000.0), -4096.0, 4096.0, 20)
	for v: float in [1.5, -2.25, 1000.125]:
		w.write_float32(v)
	w.write_string("h\u00e9llo", 32)
	w.write_angle(123.4, 12)
	w.write_quaternion(Quaternion(Vector3.UP, 0.7), 9)
	w.write_varint(2)
	for v: int in [5, 6]:
		w.write_varint(v)
		w.write_svarint(-v)
	w.write_varint(1)
	w.write_string("rule", 16)
	w.write_float32(2.5)
	w.write_varint(77)
	var bytes := w.to_bytes()

	var single := GSNetReader.new(bytes)
	var expected := {
		"uint": single.read_uint(12), "bool": single.read_bool(), "varint": single.read_varint() - 1, "svarint": single.read_svarint(),
		"range": single.read_float_range(0.0, 63.75, 8), "f32": single.read_float32(),
		"vec3": single.read_vector3_range(-4096.0, 4096.0, 20),
		"vec3_f32": Vector3(single.read_float32(), single.read_float32(), single.read_float32()),
		"string": single.read_string(32), "angle": single.read_angle(12), "quat": single.read_quaternion(9),
		"list": [{"a": 5, "b": -5}, {"a": 6, "b": -6}], "map": {"rule": 2.5}, "tail": 77, "ok": true,
	}
	var was := GSNetReader.native_unpack
	GSNetReader.native_unpack = false
	var script := GSNetReader.new(bytes)
	_check("read_fields gives what the single reads give", script.read_fields(layout, names) == expected and script.ok())
	var cuts: Array[bool] = []
	for size in bytes.size():
		cuts.append(GSNetReader.new(bytes.slice(0, size)).read_fields(layout, names)["ok"])
	# Without its last byte the body ends at the OPTIONAL row, which is an older sender's.
	_check("a body cut anywhere before its optional tail is refused", cuts.count(true) == 1 and cuts[-1])
	GSNetReader.native_unpack = true
	if GSNetReader._native_unpacker() == null:
		_missing_native("gs-sim's read_fields parity", 2)
	else:
		var native := GSNetReader.new(bytes)
		_check("gs-sim's read_fields is the script's", native.read_fields(layout, names) == expected
			and native.bit_position() == script.bit_position())
		var same := true
		for size in bytes.size():
			same = same and GSNetReader.new(bytes.slice(0, size)).read_fields(layout, names)["ok"] == cuts[size]
		_check("gs-sim refuses the same cut bodies", same)
	GSNetReader.native_unpack = was


## A comparison that cannot run without gs-sim fails here; only CI, which has no native library, may skip it.
## [param checks] is how many checks the caller leaves unrun, so the totals still add up.
func _missing_native(what: String, checks: int) -> void:
	if OS.has_environment("CI"):
		print("  (gs-sim not available, %s skipped)" % what)
		_skipped_checks += checks
		return
	_check("%s: gs-sim is loaded" % what, false)
	_skipped_checks += checks - 1


## A NaN position (a server-side physics bug) must not scramble the entity cap or the budget.
func _interest_nan(context: Dictionary) -> void:
	var all: Array[GSNetIdentity] = []
	for i in 64:
		var made := _make_entity(&"prop", 0)
		add_child(made.get_parent())
		(made.entity as Node3D).position = Vector3(float(i), 0, 0)
		made.net_id = i
		made.always_relevant = i % 7 == 3
		all.append(made)
	var observer := all[0]
	var strategy := GSNetInterestDistance.new()
	strategy.radius = 1000.0

	(observer.entity as Node3D).position = Vector3(NAN, 0, 0)
	var kept: Array = strategy.ranked(observer, all, 12, context).map(
		func(e: GSNetIdentity) -> int: return e.net_id)
	_check("a NaN observer keeps the always-relevant entities, then index order %s" % [kept],
		kept == [3, 10, 17, 24, 31, 38, 45, 52, 59, 0, 1, 2])

	(observer.entity as Node3D).position = Vector3.ZERO
	(all[1].entity as Node3D).position = Vector3(NAN, 0, 0)
	kept = strategy.ranked(observer, all, 63, context).map(
		func(e: GSNetIdentity) -> int: return e.net_id)
	_check("an entity at a NaN position ranks after every number", not kept.has(1) and kept.has(63))

	var scores := {0: NAN, 2: 1.0}
	var two: Array[GSNetIdentity] = [all[0], all[2]]
	var budget := GSNetBudget.new(context["config"])
	var order := budget.accumulate(1, two, scores)
	_check("a NaN score adds nothing to the budget", order[0] == all[2]
		and float(budget.for_peer(1).accumulators[0]) == 0.0)
	var _threaded := budget.accumulate_record(budget.for_peer(2), two, scores)
	_check("a NaN score adds nothing to the budget on a worker",
		float(budget.for_peer(2).accumulators[0]) == 0.0)

	for made in all:
		made.get_parent().queue_free()
