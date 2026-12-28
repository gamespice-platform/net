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

	var trailer: Variant = _receive.call(&"trailer", self, reader, tick)  # perf-lint: allow dynamic_call one call a snapshot
	if not trailer is Vector2i:
		return _failed_read(trailer)
	var part: int = trailer.x
	var total: int = trailer.y

	_receiving_total = total
	_receiving_mask |= 1 << part

	# Only here and once every part is in: an ack means the whole snapshot was applied, and a
	# tick with a part missing is never acknowledged, so the server re-sends it.
	if _receiving_mask == (1 << total) - 1:
		_applied_snapshot_tick = tick

	snapshot_applied.emit(tick)
	return GSResult.success(tick)


## Null to read on, else the result to return (superseded or repeated): GSSimNetReceive.admit.
func _admit_snapshot_tick(tick: int) -> GSResult:
	var applied: Variant = _receive.call(&"admit", self, tick)  # perf-lint: allow dynamic_call one call a snapshot
	return null if applied == null else GSResult.success(applied)


## Null when all entities were applied, else the result to return. Those the native batch does not hold are read
## in GSSimNetReceive.entities.
func _apply_snapshot_entities(reader: GSNetReader, count: int, tick: int) -> GSResult:
	var walked: Variant = _receive.call(&"entities", self, reader, count, tick, GSNetRegistry.ID_BITS)  # perf-lint: allow dynamic_call one call a snapshot
	if walked == null:
		return null
	if walked is bool:
		return GSResult.success(tick)
	return _failed_read(walked)


func _note_unknown_entity(net_id: int) -> void:
	GSLog.debug(CHANNEL, "state for an unknown entity", {"net_id": net_id})


## A failure from GSSimNetReceive: a behaviour's own result, or [code][version mismatch, message, detail][/code].
func _failed_read(failed: Variant) -> GSResult:
	stats.note_decode_failure()
	if failed is GSResult:
		return failed
	return GSResult.fail(GSError.CODE_VERSION if failed[0] else GSError.CODE_PARSE, failed[1], failed[2])


## Whether the waiting reconciles are put off because the last flush was dear ([member GSNetConfig.replay_time_share]).
func _replays_held() -> bool:
	return _receive.call(&"replays_held", self)  # perf-lint: allow dynamic_call one call a frame


## Keeps the waiting reconciles for a later flush. Reading a snapshot ran [code]_net_state_applied[/code] with the
## server's older state, so each is handed the prediction back, as a skipped replay does.
func _hold_reconciles() -> void:
	_flushes_held += 1
	_roster.hold_reconciles(self)


## Sets when the next flush may run from what this one cost.
func _note_flush_cost(spent_usec: int) -> void:
	_receive.call(&"note_flush_cost", self, spent_usec, REPLAY_FREE_USEC, REPLAY_HOLD_MAX_USEC)  # perf-lint: allow dynamic_call one call a flush
