extends "gs_net_clock_timing.gd"

## The half of [GSNetClock] that hands a clock to GameSpice Sim's [code]GSSimNetClock[/code], which it needs: one call an
## [method GSNetClock.advance], a snapshot or a lead report. The numbers come back into the members the reads use. docs/native.md.

const NATIVE_CLASS := &"GSSimNetClock"

var _native: RefCounted = null
var _net_log: Script = GSLog

func _make_native() -> void:
	_native = ClassDB.instantiate(NATIVE_CLASS)
	if _native == null:
		GSLog.error(CHANNEL, "GameSpice Sim is missing: a clock cannot run", {"class": NATIVE_CLASS})
	_native_stale = true
