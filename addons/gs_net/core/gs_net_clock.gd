class_name GSNetClock
extends "gs_net_clock_native.gd"

## Fixed-tick simulation time, and keeping a client's copy aligned with the server's.
##
## Three timelines: render (behind, interpolates), server (estimated), input (ahead, so commands arrive before the server needs them). Drift is corrected by scaling the tick length, never by jumping; see docs/timelines.md.


func _init(p_tick_rate: int = 60, p_is_authority: bool = false) -> void:
	tick_rate = maxi(1, p_tick_rate)
	is_authority = p_is_authority
	if is_authority:
		_counted_as_server = true
		_servers_in_process += 1
	_make_native()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _counted_as_server:
		_counted_as_server = false
		_servers_in_process -= 1


## Authority clocks alive in this process: a server that runs on this engine's steps.
##
## While one exists no clock follows the engine: a same-process server stalls with the client, so crediting the dropped time would put the client ticks ahead of it.
static var _servers_in_process: int = 0
var _counted_as_server: bool = false


## How much wall time of physics steps a client keeps up with, in seconds: [method adopt_tick_rate]
## raises the engine's step cap to cover this at the new rate.
const SLOW_FRAME_SECONDS := 0.25


func describe() -> Dictionary:
	return {
		"tick": tick,
		"rate": tick_rate,
		"authority": is_authority,
		"synced": is_synced(),
		"server_tick": server_tick(),
		"received_tick": received_tick(),
		"server_pace": snappedf(_pace, 0.001),
		"lead": _target_lead(),
		"rtt_ms": int(_rtt_ms),
		"jitter_ms": int(jitter_ms()),
		"drift": "%.2f%%" % drift_percent(),
		"snaps": _snap_count,
		"rtt_held": _rtt_rejected,
		"catch_ups": _catch_up_count,
		"lead_reported": _lead_live,
		"last_arrival_lead": _last_arrival_lead,
		"lead_reports": _lead_reports,
		"late_reports": _lead_late_reports,
		"floors": _floor_count,
		"lost_ms": int(_lost_seconds * 1000.0),
	}


## One line on where the input lead comes from, for a `net_status`.
func describe_lead() -> String:
	if _lead_live:
		return "%d ticks, from the server's reports: the last said %d early (%d reports, %d late)" % [
			tick - server_tick(), _last_arrival_lead, _lead_reports, _lead_late_reports]
	return "%d ticks, from the round trip (the server does not report it)" % _target_lead()

