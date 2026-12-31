extends "gs_net_clock_timing.gd"

## The half of [GSNetClock] that hands a clock to GameSpice Sim's [code]GSSimNetClock[/code], which it needs: one call an
## [method GSNetClock.advance], a snapshot or a lead report. The numbers come back into the members the reads use. docs/native.md.

static var _glue: Object = ClassDB.instantiate(&"GSSimNetGlue") if ClassDB.class_exists(&"GSSimNetGlue") else null
static var _frame: Object = ClassDB.instantiate(&"GSSimNetClockFrame") if ClassDB.class_exists(&"GSSimNetClockFrame") else null

const NATIVE_CLASS := &"GSSimNetClock"

var _native: RefCounted = null
var _net_log: Script = GSLog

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


# native-twin: GSSimNetGlue.lead_error
func _lead_error_native() -> float:
	return _glue.lead_error(self)
