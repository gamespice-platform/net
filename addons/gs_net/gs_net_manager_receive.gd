@tool
extends "gs_net_manager_send.gd"

## The client side of a snapshot: reading one, applying its entities and reconciling the predicted ones.


func _receive_snapshot(payload: PackedByteArray) -> GSResult:
	if is_server:
		return GSResult.fail(
			GSError.CODE_FORBIDDEN, "A server does not receive snapshots."
		)

	stats.note_received(payload.size())
	GSNetCostProbe.note(&"snapshot", GSNetCostProbe.IN, payload.size())

	var reader := GSNetReader.new(payload)

	var tick := reader.read_uint(32)
	var count := reader.read_uint(12)

	if not reader.ok():
		stats.note_decode_failure()
		return GSResult.fail(GSError.CODE_PARSE, "Truncated snapshot header.")

	var skipped := _admit_snapshot_tick(tick)
	if skipped != null:
		return skipped

	var walked := _apply_snapshot_entities(reader, count, tick)
	if walked != null:
		return walked

	var trailer := _read_snapshot_trailer(reader, tick)
	if not trailer.ok:
		return trailer
	var part: int = trailer.value.x
	var total: int = trailer.value.y

	_receiving_total = total
	_receiving_mask |= 1 << part

	# Only here and once every part is in: an ack means the whole snapshot was applied, and a
	# tick with a part missing is never acknowledged, so the server re-sends it.
	if _receiving_mask == (1 << total) - 1:
		_applied_snapshot_tick = tick

	snapshot_applied.emit(tick)
	return GSResult.success(tick)


## Null to read on, else the result to return (superseded or repeated).
func _admit_snapshot_tick(tick: int) -> GSResult:
	# Every time: a client adopts the server's tick rate after it started.
	stats.snapshot_interval_ticks = config.ticks_per_snapshot()

	# Once per tick, not per part. See [member _seen_ticks].
	if not _seen_ticks.has(tick):
		_seen_ticks.append(tick)
		if _seen_ticks.size() > SEEN_TICKS_KEPT:
			_seen_ticks.pop_front()
		stats.note_snapshot(tick)

	if tick < _receiving_tick:
		# Superseded: applying it would overwrite newer state, and its arrival time would read
		# as a sudden lead. A late part of an older tick is dropped too and re-sent unacked.
		return GSResult.success(_applied_snapshot_tick)

	if tick == _receiving_tick and _applied_snapshot_tick == tick:
		# Every part is in: a repeat. (A repeat of one part while another is missing is applied
		# again, writing the same values; it is not told apart until its trailer is read.)
		return GSResult.success(_applied_snapshot_tick)

	if tick > _receiving_tick:
		_receiving_tick = tick
		_receiving_mask = 0
		_receiving_total = 0
		# The first part to arrive is the snapshot's arrival, for timing.
		interpolator.note_arrival()
		clock.sync_from_server(tick, stats.rtt_percentile(0.5))
		interpolator.note_lateness(tick, clock.received_tick())
	return null


## Null when all entities were applied, else the result to return.
func _apply_snapshot_entities(reader: GSNetReader, count: int, tick: int) -> GSResult:
	var batch: GSNetSnapshotBatch = interpolator.snapshot_batch if interpolator != null else null
	var left := count
	while left > 0:
		# The native batch takes every entity it holds; one it does not is the script's, below.
		if batch != null and not reader.exhausted:
			left = batch.apply(interpolator, reader, left, tick)
			if batch.predicted_waiting:
				_queue_predicted(batch, tick)
			if left == 0:
				break
		left -= 1

		var net_id := reader.read_uint(GSNetRegistry.ID_BITS)
		var behaviour_count := reader.read_uint(6)

		if not reader.ok():
			stats.note_decode_failure()
			return GSResult.fail(GSError.CODE_PARSE, "Truncated snapshot entry.")

		var identity := registry.get_identity(net_id)

		if identity == null:
			# Not spawned yet or already despawned, both normal in flight; the body cannot
			# be skipped without its declarations.
			if not registry.was_recently_removed(net_id):
				GSLog.debug(
					CHANNEL, "state for an unknown entity", {"net_id": net_id}
				)
			return GSResult.success(tick)

		var applied := _apply_entity(identity, tick, reader, behaviour_count)
		if not applied.ok:
			stats.note_decode_failure()
			return applied
		if batch != null:
			batch.hold(interpolator, identity)
	return null


## Success with Vector2i(part, total).
func _read_snapshot_trailer(reader: GSNetReader, tick: int) -> GSResult:
	# Only a split snapshot or one with an unchanged list has a tail (see [method _send_to_peer]).
	var part := 0
	var total := 1
	if reader.bits_remaining() >= UNCHANGED_TAIL_MIN_BITS:
		var listed := _apply_unchanged_tail(reader, tick)
		if not listed.ok:
			stats.note_decode_failure()
			return listed
		part = reader.read_uint(4)
		total = reader.read_uint(4) + 1
		if not reader.ok() or part >= total:
			stats.note_decode_failure()
			return GSResult.fail(
				GSError.CODE_PARSE, "Bad snapshot part trailer.",
				"part %d of %d" % [part, total]  # perf-lint: allow string_build error path
			)
		# After the trailer: padding, or the input lead ([method GSNetClock.note_input_lead]).
		if reader.bits_remaining() >= INPUT_LEAD_BITS:
			var arrival := reader.read_int(INPUT_LEAD_FIELD_BITS)
			var input_tick := tick + reader.read_int(INPUT_LEAD_FIELD_BITS)
			if reader.ok():
				clock.note_input_lead(input_tick, arrival)
	elif reader.bits_remaining() >= SNAPSHOT_PART_TRAILER_BITS:
		part = reader.read_uint(4)
		total = reader.read_uint(4) + 1
		if not reader.ok() or total < 2 or part >= total:
			stats.note_decode_failure()
			return GSResult.fail(
				GSError.CODE_PARSE, "Bad snapshot part trailer.",
				"part %d of %d" % [part, total]  # perf-lint: allow string_build error path
			)
	return GSResult.success(Vector2i(part, total))


## One entity of a snapshot, client side: its body read from [param reader], or, with a null reader, an entity listed as unchanged and applied as an empty body would be ([method GSNetBehaviour.apply_unchanged]).
##
## Either way the predictor or interpolator hears of it at this tick, so a still entity's rewind and interpolation samples match.
func _apply_entity(
	identity: GSNetIdentity, tick: int, reader: GSNetReader, behaviour_count: int
) -> GSResult:
	var values := {}

	for b in range(behaviour_count):
		if b >= identity.behaviours.size():
			return GSResult.fail(
				GSError.CODE_VERSION,
				"Behaviour count mismatch.",
				"entity %d: sent %d, local has %d"
					% [identity.net_id, behaviour_count, identity.behaviours.size()]
			)

		var behaviour := identity.behaviours[b]

		# A predicted entity's state goes to reconciliation rather than being applied: applying it would
		# undo everything predicted since.
		if identity.predicted:
			# Deferred, the prediction stays in the properties until the flush: reading
			# writes the server's (older) state into them, and anything drawn or ticked
			# before the flush would otherwise see the entity a round trip back.
			var held := {}
			if config.reconcile_once_per_frame:
				for declaration in behaviour.net_vars:
					# The client never computes a server-driven value: the server's is the newest there is.
					if declaration.client_predicts:
						held[declaration.property] = behaviour._net_read_property(declaration.property)
			var applied: GSResult = GSResult.success(0)
			if reader == null:
				behaviour.apply_unchanged(tick, true)
			else:
				applied = behaviour.read_state(reader, tick, true)
			if not applied.ok:
				return applied
			behaviour._authoritative_into(values)
			for property: StringName in held:
				behaviour._net_write_property(property, held[property])
		else:
			var applied2: GSResult = GSResult.success(0)
			if reader == null:
				behaviour.apply_unchanged(tick)
			else:
				applied2 = behaviour.read_state(reader, tick)
			if not applied2.ok:
				return applied2

			# What the server last SENT, not what the property holds: an interpolated property holds the interpolator's blend, which handed back
			# as the server's word freezes the entity part of the way (history.md #17, #18). Straight from the baseline
			# ([method GSNetBehaviour.received_values] without the dictionary it builds per entity per snapshot).
			var baseline := behaviour._baseline
			for declaration in behaviour.net_vars:
				if declaration.interpolate and baseline.has(declaration.property):
					values[declaration.property] = baseline[declaration.property]

	if identity.predicted:
		if config.reconcile_once_per_frame:
			_queue_reconcile(identity, tick, values)
		else:
			_reconcile(identity, tick, values)
	elif not values.is_empty():
		interpolator.push(identity.net_id, tick, values)

	return GSResult.success(tick)


## Leaves [param identity]'s reconcile against [param values] at [param tick] for [method flush_reconcile]. The newest tick wins: `values` is the
## server's whole state (absent filled from what came before), so an older snapshot's has nothing the newer one lacks.
func _queue_reconcile(identity: GSNetIdentity, tick: int, values: Dictionary) -> void:  # perf-lint: allow untyped_array the state dictionary every reconcile takes
	var waiting: Array = _pending_reconcile.get(identity.net_id, _NO_PENDING)  # perf-lint: allow untyped_array the queue entry [method flush_reconcile] reads
	if waiting.is_empty():
		_pending_reconcile[identity.net_id] = [identity, tick, values, false]  # perf-lint: allow alloc once per entity per flush, the flush consumes it
		return
	if int(waiting[1]) > tick:
		return
	_reconciles_coalesced += 1
	# Only this queue holds the entry: refilled in place for the newer tick.
	waiting[0] = identity
	waiting[1] = tick
	waiting[2] = values
	waiting[3] = false


## Queues the predicted entities [param batch] just applied, as [method _apply_entity] does one.
func _queue_predicted(batch: GSNetSnapshotBatch, tick: int) -> void:
	var rows := batch.take_predicted()
	for i in range(0, rows.size() - 1, 2):
		var identity := registry.get_identity(int(rows[i]))
		if identity != null:
			_queue_reconcile(identity, tick, rows[i + 1])


## [method _apply_unchanged_tail]'s id list and repeat batch, cleared and refilled per snapshot
## rather than made. Packed arrays copy on write, so a callee that keeps one keeps its own.
var _tail_ids := PackedInt32Array()
var _tail_repeat := PackedInt64Array()


## The unchanged list in a snapshot part's tail (see [method _write_unchanged_tail]): every id in it applied as an entity with an empty body. An id this client does not hold is skipped; there is nothing to step over. Leaves the reader at the part trailer.
func _apply_unchanged_tail(reader: GSNetReader, tick: int) -> GSResult:
	var native: GSNetSnapshotBatch = interpolator.snapshot_batch if interpolator != null else null
	if native != null and not reader.exhausted:
		var out := native.apply_tail(interpolator, reader, tick, UNCHANGED_TAIL_MARK, MAX_UNCHANGED_LISTED)
		if not out.is_empty():
			if native.predicted_waiting:
				_queue_predicted(native, tick)
			# What it does not hold is the script's, as is an entity with no sample to repeat.
			_tail_ids.clear()
			var others_end := 4 + out[3]
			for i in range(4, others_end):
				_tail_ids.append(out[i])
			for i in range(others_end, out.size()):
				_push_baseline(out[i], tick)
			var applied := _apply_listed(tick)
			return GSResult.success(out[1]) if applied.ok else applied

	var mark := reader.read_uint(8)
	if not reader.ok() or mark != UNCHANGED_TAIL_MARK:
		return GSResult.fail(GSError.CODE_PARSE, "Bad snapshot tail.", "mark %d" % mark)  # perf-lint: allow string_build error path

	var run_count := _read_gamma(reader)
	if run_count < 0 or run_count > MAX_UNCHANGED_LISTED:
		return GSResult.fail(GSError.CODE_PARSE, "Bad unchanged-entity list.")

	# The members themselves, not locals: a local copy of a packed array would copy on write.
	_tail_ids.clear()
	var cursor := 0
	for _r in run_count:
		var gap := _read_gamma(reader)
		var length := _read_gamma(reader) + 1
		if gap < 0 or length < 1 or _tail_ids.size() + length > MAX_UNCHANGED_LISTED:
			return GSResult.fail(GSError.CODE_PARSE, "Bad unchanged-entity run.")
		var first := cursor + gap
		if first + length > (1 << GSNetRegistry.ID_BITS):
			return GSResult.fail(GSError.CODE_PARSE, "Unchanged-entity run out of range.")
		for id in range(first, first + length):
			_tail_ids.append(id)
		cursor = first + length

	# Read whole before applying any: a list that turns out truncated must change nothing.
	return _apply_listed(tick)


## Applies the entities of [member _tail_ids] as unchanged at [param tick]. Success with how many are listed.
func _apply_listed(tick: int) -> GSResult:
	var batch := config.batch_unchanged
	_tail_repeat.clear()
	for net_id in _tail_ids:
		var identity := registry.get_identity(net_id)
		if identity == null:
			continue
		if batch and not identity.predicted:
			# What [method _apply_entity] does for a still remote entity, minus the values it would build and push: those repeat the track's newest sample, below.
			for behaviour in identity.behaviours:
				behaviour.apply_unchanged(tick)
			_tail_repeat.append(net_id)
			continue
		var applied := _apply_entity(identity, tick, null, identity.behaviours.size())
		if not applied.ok:
			return applied

	if not _tail_repeat.is_empty():
		for net_id in interpolator.push_repeat_batch(_tail_repeat, tick):
			_push_baseline(net_id, tick)

	return GSResult.success(_tail_ids.size())


## The ordinary push of a still entity, for one with no earlier sample to repeat.
func _push_baseline(net_id: int, tick: int) -> void:
	var identity := registry.get_identity(net_id)
	if identity == null:
		return
	var values := _interpolated_baseline(identity)
	if not values.is_empty():
		interpolator.push(net_id, tick, values)


## What the server last SENT for [param identity]'s interpolated properties, as [method _apply_entity] hands the interpolator.
func _interpolated_baseline(identity: GSNetIdentity) -> Dictionary:
	var values := {}
	for behaviour in identity.behaviours:
		var baseline := behaviour._baseline
		for declaration in behaviour.net_vars:
			if declaration.interpolate and baseline.has(declaration.property):
				values[declaration.property] = baseline[declaration.property]
	return values


## Whether the waiting reconciles are put off because the last flush was dear ([member GSNetConfig.replay_time_share]).
func _replays_held() -> bool:
	if _replay_due_usec == 0:
		return false
	if Time.get_ticks_usec() >= _replay_due_usec:
		_replay_due_usec = 0
		return false
	return true


## Keeps the waiting reconciles for a later flush. Reading a snapshot ran [code]_net_state_applied[/code] with the
## server's older state, so each is handed the prediction back, as a skipped replay does.
func _hold_reconciles() -> void:
	_flushes_held += 1
	for net_id: int in _pending_reconcile:
		var entry: Array = _pending_reconcile[net_id]  # perf-lint: allow untyped_array the queue entry [method flush_reconcile] reads
		if entry[3]:
			continue
		entry[3] = true
		var identity: GSNetIdentity = registry.get_identity(net_id)
		if identity == null or identity != entry[0]:
			continue
		for behaviour in identity.behaviours:
			behaviour._net_state_applied(int(entry[1]))


## Sets when the next flush may run from what this one cost.
func _note_flush_cost(spent_usec: int) -> void:
	var share := config.replay_time_share
	if share <= 0.0 or share >= 1.0 or spent_usec < REPLAY_FREE_USEC:
		return
	var wait := int(float(spent_usec) * (1.0 - share) / share)
	_replay_due_usec = Time.get_ticks_usec() + mini(wait, REPLAY_HOLD_MAX_USEC)


func _reconcile(identity: GSNetIdentity, tick: int, values: Dictionary) -> void:
	var started := Time.get_ticks_usec()
	predictor.reconcile(
		identity, tick, values, _local_inputs, clock.tick,
		clock.tick_duration()
	)
	_local_inputs.acknowledge(tick)
	_perf_reconcile_usec += Time.get_ticks_usec() - started
	_perf_reconciles += 1
	_perf_replayed_ticks += predictor._last_replay_ticks
