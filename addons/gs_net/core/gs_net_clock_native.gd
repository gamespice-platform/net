extends "gs_net_clock_timing.gd"

## The half of [GSNetClock] that hands a client's clock to GameSpice Sim's [code]GSSimNetClock[/code]: one call an
## [method GSNetClock.advance], a snapshot or a lead report. The numbers come back into the members below, so what reads them is
## script either way. Without the library, with [member native] false, on a server or in a subclass the script runs. docs/native.md.

const NATIVE_CLASS := &"GSSimNetClock"

## False: clocks made from now on run in script. For tests and measurements.
static var native := true

var _native: RefCounted = null

## Bits of a row's last column.
const _STATE_CHANGED := 1
const _NOTED := 2

## Kinds of a log line, as [code]net_clock.rs[/code] numbers them.
enum { NOTE_DROPPED, NOTE_LOST_TIME, NOTE_SAMPLED, NOTE_SYNCED, NOTE_SNAPPED, NOTE_CAUGHT_UP, NOTE_FLOORED,
	NOTE_SNAPPED_REPORTED, NOTE_CAUGHT_UP_REPORTED, NOTE_PACE, NOTE_LIVE, NOTE_HELD }


## Whether GameSpice Sim runs this clock.
func is_native() -> bool:
	return _native != null


## Runs this clock in script from here on: for a test that reaches into the script's own state. Call it before the first [method GSNetClock.advance].
func use_script() -> void:
	_native = null


## How many stalls are remembered for the round trips measured across them.
func stall_count() -> int:
	return _native.call(&"stall_count") if _native != null else _stalls.size()


func _find_native() -> void:
	if native and ClassDB.class_exists(NATIVE_CLASS):
		_native = ClassDB.instantiate(NATIVE_CLASS)
		_native_stale = true


func _configure_native() -> void:
	_native_stale = false
	_native.call(&"configure", tick_rate, input_margin_ticks, adaptive_margin, lead_slack_ticks, pace_hold)


func _advance_native(delta: float, max_ticks: int, served: bool) -> int:
	if _native_stale:
		_configure_native()
	return _take_row(_native.call(&"advance", delta, max_ticks, follow_engine_time, served,
		tick, _received_tick, _receive_slip, _slip))


func _sync_native(sampled: int, rtt: float, served: bool) -> void:
	if _native_stale:
		_configure_native()
	_take_row(_native.call(&"sync_from_server", sampled, rtt, GSLog.enabled(GSLog.Level.TRACE, CHANNEL),
		follow_engine_time, served, tick, _received_tick, _receive_slip, _slip))


func _note_lead_native(produced: int, arrival_lead: int) -> void:
	if _native_stale:
		_configure_native()
	_take_row(_native.call(&"note_input_lead", produced, arrival_lead, tick, _received_tick, _receive_slip, _slip))


## [param frame] below 0 is a moment outside a physics step ([method GSNetClock.note_engine_time]).
func _note_engine_native(frame: int, wall_usec: int, physics_frames: int, physics_rate: int, max_steps: int) -> void:
	if _native_stale:
		_configure_native()
	_take_row(_native.call(&"note_engine", frame, wall_usec, physics_frames, physics_rate, max_steps,
		tick, _received_tick, _receive_slip, _slip))


## Takes one call's row into the members. Returns the ticks to run.
func _take_row(row: PackedFloat64Array) -> int:
	tick = int(row[1])
	_received_tick = int(row[2])
	_receive_slip = row[3]
	_slip = row[4]
	_slip_recovery = row[5]
	_accumulator = row[6]
	_pace = row[7]
	_drift_scale = row[8]
	_local_ticks = row[9]
	_lead_target = row[10]
	var changed := int(row[11])
	if changed != 0:
		_take_changes(changed)
	return int(row[0])


func _take_changes(changed: int) -> void:
	if changed & _STATE_CHANGED:
		var state: PackedFloat64Array = _native.call(&"state")
		_rtt_ms = state[0]
		_jitter_ms = state[1]
		_arrival_jitter_ms = state[2]
		_synced = state[3] != 0.0
		_lead_live = state[4] != 0.0
		_snap_count = int(state[5])
		_catch_up_count = int(state[6])
		_floor_count = int(state[7])
		_lead_reports = int(state[8])
		_lead_late_reports = int(state[9])
		_last_arrival_lead = int(state[10])
		_lost_seconds = state[11]
		_lost_count = int(state[12])
		_rtt_rejected = int(state[13])
	if changed & _NOTED:
		var notes: Array[PackedFloat64Array] = _native.call(&"notes")
		for note in notes:
			_log_note(note)


## Writes one of the library's log lines as the script writes its own.
func _log_note(note: PackedFloat64Array) -> void:
	var a := note[10]
	var b := note[11]
	var c := note[12]
	match int(note[0]):
		NOTE_DROPPED:
			GSLog.debug(CHANNEL, "dropped ticks to avoid a catch-up spiral", {"ticks": int(a)})
		NOTE_LOST_TIME:
			GSLog.debug(CHANNEL, "the engine dropped time; local time follows the wall clock",
				{"seconds": snappedf(a, 0.001), "ticks": snappedf(b, 0.1),
				"tick": int(note[1]), "received": int(note[2]), "synced": c != 0.0})
		NOTE_SAMPLED:
			GSLog.trace(CHANNEL, "snapshot sampled", _noted(note, {"server_tick": int(a), "rtt_in": snappedf(b, 0.1)}))
		NOTE_SYNCED:
			GSLog.info(CHANNEL, "clock synced", {"tick": int(note[1]), "rtt": int(note[4]), "lead": int(a)})
		NOTE_SNAPPED:
			GSLog.warn(CHANNEL, "clock snapped; predicted state is stale",
				_noted(note, {"error_ticks": int(a), "snaps": int(b)}))
		NOTE_CAUGHT_UP:
			GSLog.debug(CHANNEL, "clock caught up; it had fallen behind the server",
				{"behind_ticks": int(a), "catch_ups": int(b)})
		NOTE_FLOORED:
			GSLog.debug(CHANNEL, "clock caught up; it was behind the server",
				_noted(note, {"behind_ticks": int(a), "floors": int(b), "lead_pos": snappedf(c, 0.1)}))
		NOTE_SNAPPED_REPORTED:
			GSLog.warn(CHANNEL, "clock snapped; predicted state is stale",
				_noted(note, {"error_ticks": int(a), "snaps": int(b), "round_trip_error": int(c)}))
		NOTE_CAUGHT_UP_REPORTED:
			GSLog.debug(CHANNEL, "clock caught up to the reported lead", {"behind_ticks": int(a), "catch_ups": int(b)})
		NOTE_PACE:
			GSLog.info(CHANNEL, "clock follows the server's pace",
				_noted(note, {"pace": snappedf(a, 0.001), "was": snappedf(b, 0.001)}))
		NOTE_LIVE:
			GSLog.info(CHANNEL, "input lead follows the server's reports",
				_noted(note, {"lead": int(a), "arrival_lead": int(b)}))
		NOTE_HELD:
			GSLog.debug(CHANNEL, "round trip held; a stall explains it",
				{"rtt": snappedf(a, 0.1), "held": snappedf(b, 0.1), "base": snappedf(c, 0.1), "held_count": int(note[13])})


## The numbers a noted decision was made from, as [method _state_fields] has them, then [param own].
func _noted(note: PackedFloat64Array, own: Dictionary) -> Dictionary:
	var fields := _fields(int(note[1]), int(note[2]), note[3], note[4], note[5], int(note[6]), int(note[7]),
		note[8], note[9] != 0.0)
	fields.merge(own)
	return fields


## The numbers a clock decision was made from, for a log line: what a snap or a lead report is
## read against.
func _state_fields() -> Dictionary:
	return _fields(tick, _received_tick, _local_ticks, _rtt_ms, jitter_ms(), one_way_ticks(), _target_lead(),
		_lead_target, _lead_live)


static func _fields(at: int, received: int, local: float, rtt: float, jitter: float, one_way: int, lead: int,
		reported: float, live: bool) -> Dictionary:
	return {
		"tick": at, "received": received, "local": snappedf(local, 0.1),
		"rtt": snappedf(rtt, 0.1), "jitter": snappedf(jitter, 0.1),
		"one_way": one_way, "target_lead": lead,
		"reported": snappedf(reported, 0.1), "live": live,
	}
