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


## Whether a server's clock is alive in this process, so this clock does not follow the
## engine's dropped time ([member _servers_in_process]).
static func server_in_process() -> bool:
	return _servers_in_process > 0


## How much wall time of physics steps a client keeps up with, in seconds: [method adopt_tick_rate]
## raises the engine's step cap to cover this at the new rate.
const SLOW_FRAME_SECONDS := 0.25


## Sets the engine's physics rate to [param rate] and lets it run a quarter second of ticks in one frame. Call it where a client adopts the server's tick rate, in place of setting [code]Engine.physics_ticks_per_second[/code] alone.
##
## The engine silently drops time past [code]max_physics_steps_per_frame[/code]; the cap is raised, never lowered. (API 7.)
static func adopt_tick_rate(rate: int) -> void:
	if rate <= 0:
		return
	var steps := ceili(SLOW_FRAME_SECONDS * float(rate))
	var raised := Engine.max_physics_steps_per_frame < steps
	if raised:
		Engine.max_physics_steps_per_frame = steps
	Engine.physics_ticks_per_second = rate
	GSLog.debug(CHANNEL, "adopted a tick rate", {
		"rate": rate, "max_steps": Engine.max_physics_steps_per_frame, "raised": raised,
	})


## Seconds in one tick.
func tick_duration() -> float:
	return 1.0 / float(tick_rate)


## The share of its nominal rate the server is followed at: below 1.0 while it holds fewer ticks
## a second than [member tick_rate] (an overloaded server), 1.0 otherwise.
func server_pace() -> float:
	return _pace


## Advances by a frame's worth of time and returns how many ticks to simulate. Loop over the return
## value: 0 on a short frame, more than 1 after a long one.
func advance(delta: float, max_ticks: int = 8) -> int:
	if is_authority:
		return _advance_authority_native(delta, max_ticks)
	return _advance_native(delta, max_ticks, _servers_in_process > 0)


## The engine's frame counter, wall clock (microseconds), physics steps run (counting the current one), physics rate and step cap, at a frame's first physics step.
##
## Wall time no step covers, beyond a small margin, is time the engine DROPPED; local time and both timelines move on by it. A frame that drops runs exactly its cap, so the gap less a whole cap is dropped for certain, before the frame's commands are stamped.
func note_engine_frame(frame: int, wall_usec: int, physics_frames: int, physics_rate: int,
		max_steps: int = 8) -> void:
	if not is_authority:
		_note_engine_native(maxi(0, frame), wall_usec, physics_frames, physics_rate, max_steps)


## The same, at any moment outside a physics step. [method sync_from_server] calls it before it reads a snapshot, so a stall seen first in the receive phase is credited once, not again at the next step.
func note_engine_time(wall_usec: int, physics_frames: int, physics_rate: int,
		max_steps: int = 8) -> void:
	if not is_authority:
		_note_engine_native(-1, wall_usec, physics_frames, physics_rate, max_steps)


## Seconds of wall time the engine dropped that [method note_engine_frame] and [method
## note_engine_time] credited, and how many times they found any.
func lost_seconds() -> float:
	return _lost_seconds


func lost_count() -> int:
	return _lost_count


## Times the input timeline was found behind the absolute floor ([method sync_from_server])
## and jumped, while the reports steered it.
func floor_count() -> int:
	return _floor_count


## Interpolation factor between the previous tick and the current one, 0..1.
##
## Not what a renderer wants: it only changes inside [method advance], so it is constant across frames drawn within one physics step. Use [method render_alpha] or the engine's physics fraction.
func alpha() -> float:
	return clampf(_accumulator * _pace / tick_duration(), 0.0, 1.0)


## What to add to [method received_tick] for anything DRAWN on the receive timeline, in ticks: the re-anchoring it has not followed yet, taken up at [constant RECEIVE_RECOVERY].
##
## The timeline moves in whole ticks; drawn as it is, remote entities would jump a tick. Only what is drawn follows gently.
func receive_slip(physics_fraction: float = -1.0, physics_delta: float = -1.0) -> float:
	if _receive_slip == 0.0:
		return 0.0
	if physics_fraction < 0.0:
		physics_fraction = Engine.get_physics_interpolation_fraction()
	if physics_delta <= 0.0:
		physics_delta = 1.0 / float(maxi(1, Engine.physics_ticks_per_second))
	return move_toward(_receive_slip, 0.0,
		RECEIVE_RECOVERY * float(tick_rate) * clampf(physics_fraction, 0.0, 1.0) * physics_delta)


## How far through the newest tick's step a frame drawn NOW is, in ticks: the engine's physics fraction ([param physics_fraction] of a [param physics_delta]-second frame, both read when negative) plus what is left of the last slip. Usually 0..1; -1 to 2 while a slip is taken up.
##
## A slip is a physics frame that ran no tick, or two (drift stretches ticks). Drawn at the engine's fraction alone the eye would step back or double; a slip moves this by the tick gained or lost and [constant SLIP_RECOVERY] takes it back. Not a fraction of the clock's accumulator: that extrapolates through landings and walls.
func render_alpha(physics_fraction: float = -1.0, physics_delta: float = -1.0) -> float:
	if physics_fraction < 0.0:
		physics_fraction = Engine.get_physics_interpolation_fraction()
	var frac := clampf(physics_fraction, 0.0, 1.0)
	if _slip == 0.0:
		return frac
	# Taken up within the frame as well as across frames, so the drawing is continuous at
	# every physics frame and not just on average.
	if physics_delta <= 0.0:
		physics_delta = 1.0 / float(maxi(1, Engine.physics_ticks_per_second))
	# Clamped to -1..2: never more than a tick before the frame's first tick, nor a tick past
	# the extrapolation a renderer already allows past 1.
	return clampf(frac + move_toward(_slip, 0.0, _slip_recovery * float(tick_rate) * frac * physics_delta),
		-1.0, 2.0)


## Feeds a sample from the server: the tick it reported and the round trip.
##
## The estimate is [code]server_tick + half the round trip[/code]: the tick is one-way-latency old on arrival.
func sync_from_server(server_tick: int, rtt_ms: float) -> void:
	if not is_authority:
		_sync_native(server_tick, rtt_ms, _servers_in_process > 0)


## What the server said about this client's commands: the one for [param input_tick] was the latest to arrive in the last period, [param arrival_lead] ticks before the server needed it (0 just in time, below 0 late). Called by [method GSNetManager.receive_snapshot].
##
## Measured against the time the command was sent, less what it arrived with, plus [member lead_slack_ticks]: that already counts every correction since, so a report a round trip old never corrects twice. The downlink is not in it.
func note_input_lead(input_tick: int, arrival_lead: int) -> void:
	if not is_authority:
		_note_lead_native(input_tick, arrival_lead)


## Ticks the input timeline is behind (+) or ahead (-) of where it is being steered: the
## reported lead once there is one ([method is_lead_reported]), the round trip's before. What
## a suite asks to see the clock settle.
func lead_error() -> float:
	return _lead_error_native()


## Whether the input timeline is steered by the server's reports ([method note_input_lead])
## rather than by the round trip.
func is_lead_reported() -> bool:
	return _lead_live


## The lead the input timeline is steered to, in ticks ahead of local time: the most needed
## by any report in the lead window. 0 before the first report.
func reported_lead() -> float:
	return _lead_target


## Reports taken, and how many said a command had come late.
func lead_reports() -> int:
	return _lead_reports


func late_lead_reports() -> int:
	return _lead_late_reports


func reset(start_tick: int = 0) -> void:
	_take_row(_native.call(&"reset", start_tick))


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

