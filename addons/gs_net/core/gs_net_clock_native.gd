extends "gs_net_clock_timing.gd"

## The half of [GSNetClock] that hands a clock to GameSpice Sim's [code]GSSimNetClock[/code], which it needs: one call an
## [method GSNetClock.advance], a snapshot or a lead report. The numbers come back into the members the reads use. docs/native.md.

static var _glue: Object = ClassDB.instantiate(&"GSSimNetGlue") if ClassDB.class_exists(&"GSSimNetGlue") else null
static var _frame: Object = ClassDB.instantiate(&"GSSimNetClockFrame") if ClassDB.class_exists(&"GSSimNetClockFrame") else null

const NATIVE_CLASS := &"GSSimNetClock"

var _native: RefCounted = null

## Kinds of a log line, as [code]net_clock.rs[/code] numbers them.
enum { NOTE_DROPPED, NOTE_LOST_TIME, NOTE_SAMPLED, NOTE_SYNCED, NOTE_SNAPPED, NOTE_CAUGHT_UP, NOTE_FLOORED,
	NOTE_SNAPPED_REPORTED, NOTE_CAUGHT_UP_REPORTED, NOTE_PACE, NOTE_LIVE, NOTE_HELD }


## Whether GameSpice Sim runs this clock.
func is_native() -> bool:
	return _native != null


## How many stalls are remembered for the round trips measured across them.
func stall_count() -> int:
	return _native.call(&"stall_count")


func _make_native() -> void:
	_native = ClassDB.instantiate(NATIVE_CLASS)
	if _native == null:
		GSLog.error(CHANNEL, "GameSpice Sim is missing: a clock cannot run", {"class": NATIVE_CLASS})
	_native_stale = true


func _configure_native() -> void:
	_native_stale = false
	_native.call(&"configure", tick_rate, input_margin_ticks, adaptive_margin, lead_slack_ticks, pace_hold)


# native-twin: GSSimNetGlue.lead_error
func _lead_error_native() -> float:
	return _glue.lead_error(self)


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


## The numbers a noted decision was made from, then [param own].
func _noted(note: PackedFloat64Array, own: Dictionary) -> Dictionary:
	var fields := _fields(int(note[1]), int(note[2]), note[3], note[4], note[5], int(note[6]), int(note[7]),
		note[8], note[9] != 0.0)
	fields.merge(own)
	return fields


## The numbers a clock decision was made from: what a snap or a lead report is read against.
static func _fields(at: int, received: int, local: float, rtt: float, jitter: float, one_way: int, lead: int,
		reported: float, live: bool) -> Dictionary:
	return {
		"tick": at, "received": received, "local": snappedf(local, 0.1),
		"rtt": snappedf(rtt, 0.1), "jitter": snappedf(jitter, 0.1),
		"one_way": one_way, "target_lead": lead,
		"reported": snappedf(reported, 0.1), "live": live,
	}
