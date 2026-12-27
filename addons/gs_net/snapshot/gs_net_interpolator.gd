class_name GSNetInterpolator
extends RefCounted

## Renders remote entities smoothly from snapshots that arrive unevenly: the front of GameSpice Sim's [code]GSSimInterpolator[/code], which holds the samples, the buffer and the draw.
##
## Renders slightly in the past, far enough that the snapshots bracketing the render time have arrived, and interpolates between them. The buffer grows quickly when snapshots arrive late and shrinks slowly, so a good link sees less delay. Lag compensation rewinds by the same amount.

const CHANNEL := "net.interp"
## Samples kept per entity: the buffer plus a burst of out-of-order arrivals.
const TRACK_CAPACITY := 32
const NATIVE_CLASS := &"GSSimInterpolator"

## Kept for games that still set them; neither has a second path to choose.
static var native_enabled := true
static var native_tracks_only := true

var config: GSNetConfig
## The whole-snapshot decode ([GSNetSnapshotBatch]), or null with [member GSNetConfig.snapshot_batch] off.
var snapshot_batch: GSNetSnapshotBatch = null

var _native: Object = null
## The settings the library was last given, so a change at run time (a cvar) reaches it: [method _match_config].
var _cut_distance := 0.0
var _cut_property := &""
var _adaptive := true
var _tick_rate := -1
var _snapshot_rate := -1
var _extrapolation := -1.0
var _ease_max := -1.0
var _ease_sec := -1.0


func _init(p_config: GSNetConfig) -> void:
	config = p_config
	_native = ClassDB.instantiate(NATIVE_CLASS)
	if _native == null:
		GSLog.error(CHANNEL, "GameSpice Sim's library is missing: remote entities cannot be drawn", {"class": NATIVE_CLASS})
		return
	_native.buffer_start(config.interpolation_buffer)
	_native.set_settled_skip(config.skip_settled_interp)
	_native.set_lean(config.lean_interp)
	_match_config()
	snapshot_batch = GSNetSnapshotBatch.create(config, self)


## Tells the library of the settings it reads, when one changed. Once per snapshot and frame.
func _match_config() -> void:
	if config.teleport_distance != _cut_distance or config.teleport_property != _cut_property:
		_cut_distance = config.teleport_distance
		_cut_property = config.teleport_property
		_native.set_teleport_cut(_cut_property, _cut_distance)
	if config.tick_rate == _tick_rate and config.snapshot_rate == _snapshot_rate and config.adaptive_interpolation == _adaptive \
			and config.max_extrapolation_sec == _extrapolation and config.resume_ease_max == _ease_max and config.resume_ease_sec == _ease_sec:
		return
	_tick_rate = config.tick_rate
	_snapshot_rate = config.snapshot_rate
	_adaptive = config.adaptive_interpolation
	_extrapolation = config.max_extrapolation_sec
	_ease_max = config.resume_ease_max
	_ease_sec = config.resume_ease_sec
	_native.buffer_configure(_adaptive, float(_tick_rate), float(config.ticks_per_snapshot()), _extrapolation, _ease_max, _ease_sec)


## Whether GameSpice Sim's library is there; nothing is drawn without it.
func is_native() -> bool:
	return _native != null


## Whether [method drawn_at] answers: [member GSNetConfig.lean_interp].
func keeps_draws() -> bool:
	return _native != null and config.lean_interp


## What the latest [method apply_frame] drew for [param property] of [param net_id], whatever snapshot came since; null when it drew none.
func drawn_at(net_id: int, property: StringName) -> Variant:
	return _native.drawn_at(net_id, property)


## Indices into [param net_ids], ascending, of the entities whose position [param property] can be within [param reach_sq] of [param at] (last draw or a newest sample; an unknown id always is): the caller tests those.
func near_ids(net_ids: PackedInt64Array, property: StringName, at: Vector3, reach_sq: float) -> Variant:
	return _native.near_ids(net_ids, property, at, reach_sq)


## [method near_ids] within [param near_sq], each read where a view had it ([method value_between] of [param older] and [param newer], or [method value_at] when [param older] is negative, at [param render_tick])
## and left out farther than [param reach_sq] from [param at]: rows `[index, 1, x, y, z]`, or `[index, 0, 0, 0, 0]` for one with no such reading, which the caller places.
func near_between(net_ids: PackedInt64Array, property: StringName, at: Vector3, near_sq: float, reach_sq: float, older: int, newer: int, render_tick: float, cut: float = 0.0) -> Variant:
	return _native.near_between(net_ids, property, at, near_sq, reach_sq, older, newer, render_tick, cut)


## The targets a firing command names, in [param net_ids] order: `[id, tick - older, newer - older]`, with the ease `x, y, z` appended when the last draw sat off its line. [param bodies] is where each stands, [param feet] its [param property] now; docs/native.md lists the ten numbers of [param shot].
func view_targets(net_ids: PackedInt64Array, bodies: PackedVector3Array, feet: PackedVector3Array, property: StringName, eye: Vector3, aim: Vector3, shot: PackedFloat64Array) -> Variant:
	return _native.view_targets(net_ids, bodies, feet, property, eye, aim, shot)


## [method view_targets] over the living players of [param roster], a gs-sim `GSSimViewRoster` the caller writes when one joins, leaves, dies or comes back.
func view_roster_targets(roster: Object, property: StringName, eye: Vector3, aim: Vector3, shot: PackedFloat64Array) -> Variant:
	return _native.view_roster_targets(roster, property, eye, aim, shot)


## Hands a copy-only [method GSNetBehaviour._net_interpolated] to GameSpice Sim: each frame, inside [method apply_frame], every [param pairs] entry (behaviour -> state property) is copied onto the
## object [param node] reaches through [param chain] (empty: the node), then [code]node.global_position[/code] is set to its [param position]; the hook is not called, nor anything once [param node] is freed.
## Never call it from inside the hook (the library is mid-apply there and panics on re-entry): defer it.
func bind_mirror(behaviour: GSNetBehaviour, node: Node3D, chain: PackedStringArray, pairs: Dictionary, position: StringName) -> bool:
	_native.bind_mirror(behaviour, node, chain, pairs, position)
	return true


## Back to [method GSNetBehaviour._net_interpolated] for [param behaviour].
func unbind_mirror(behaviour: GSNetBehaviour) -> void:
	_native.unbind_mirror(behaviour)


## Behaviours [method bind_mirror] bound.
func mirror_count() -> int:
	return _native.mirror_count()


## Records a snapshot's values for an entity. For the entities [member snapshot_batch] does not hold.
func push(net_id: int, tick: int, values: Dictionary) -> void:
	_match_config()
	_native.push(net_id, tick, values)


## [method push] at [param tick] for every entity in [param net_ids] whose state did not change: each gets a sample with its newest sample's values. Returns the ids it could not repeat (no
## earlier sample, or one at this tick or later), for the caller to [method push] the ordinary way.
func push_repeat_batch(net_ids: PackedInt64Array, tick: int) -> PackedInt64Array:
	return _native.push_repeat(net_ids, tick)


## Notes that a snapshot arrived, for the adaptive buffer.
## Once per snapshot, not per entity: what is measured is how regularly packets land.
func note_arrival() -> void:
	_match_config()
	if _native.note_arrival():
		_log_moved()


## Notes how late the snapshot for [param tick] arrived: [param received_tick] is the clock's receive timeline once it has seen it ([method GSNetClock.received_tick]), so this is the time the packet spent over the quickest, in ticks.
## The buffer must cover the interval, plus how late packets are, plus one more interval when one goes missing; sizing from arrival gaps alone fell about a third short.
func note_lateness(tick: int, received_tick: int) -> void:
	_match_config()
	if _native.note_lateness(tick, received_tick):
		_log_moved()


## Only when the delay crossed a whole snapshot, which is what the player pays in latency.
func _log_moved() -> void:
	GSLog.debug(CHANNEL, "the interpolation buffer moved", describe())


## Moves the drawn buffer toward its target by at most a fifth of the time that passed. [method draw_frame] does it too.
func advance(elapsed_sec: float) -> void:
	_match_config()
	_native.advance(elapsed_sec)


## Interpolated values for an entity at the current render time.
##
## Empty when there is nothing to show yet. [param server_tick] is a float on purpose: a renderer runs between ticks (see [method GSNetManager.interpolate_frame]).
func sample(net_id: int, server_tick: float) -> Dictionary:
	return _native.sample(net_id, server_tick - delay_ticks(), config.max_extrapolation_sec * float(config.tick_rate))


## [param property] as drawn at [param render_tick]: the bracketing samples blended, the newest
## past the end, null when unknown or older than the buffer. A jump over [param cut] after it
## is a teleport. Counts nothing, never extrapolates (docs/prediction.md#bumping-a-remote).
func value_at(net_id: int, property: StringName, render_tick: float, cut: float = 0.0) -> Variant:
	return _native.value_at(net_id, property, render_tick, cut)


## The two snapshot ticks [method value_at] blends at [param render_tick] (x older, y newer;
## equal past the newest); (-1, -1) before the oldest. A command carries them so the server
## rewinds between the same two (docs/prediction.md#bumping-a-remote).
func bracket_at(render_tick: float) -> Vector2i:
	return _native.bracket_at(render_tick)


## [param property] blended between the samples at exactly [param older_tick] and
## [param newer_tick] ([method bracket_at]) at [param render_tick]; null when either sample is
## missing, or with [param cut] past a teleport as in [method value_at]. Counts nothing.
func value_between(net_id: int, property: StringName, older_tick: int, newer_tick: int, render_tick: float, cut: float = 0.0) -> Variant:
	return _native.value_between(net_id, property, older_tick, newer_tick, render_tick, cut)


## Applies interpolated values to one entity's behaviours, for a host that draws by hand.
##
## Only properties declared [member GSNetVar.interpolate] are written; the rest were applied when the snapshot arrived.
func apply(identity: GSNetIdentity, server_tick: float) -> void:
	if identity == null or identity.is_predicted():
		return
	_match_config()
	_native.draw_one(identity.net_id, identity.behaviours, server_tick)


## [method apply] for every entity in [param identities], one frame, in one call.
func apply_frame(identities: Array[GSNetIdentity], server_tick: float) -> void:
	draw_frame(identities, server_tick, -1.0)


## [method advance] by [param elapsed_sec] (negative: not at all), then [method apply_frame]. [method GSNetManager.interpolate_frame] calls this.
func draw_frame(identities: Array[GSNetIdentity], server_tick: float, elapsed_sec: float) -> void:
	_match_config()
	_native.frame(identities, server_tick, elapsed_sec)


func forget(net_id: int) -> void:
	_native.forget(net_id)
	if snapshot_batch != null:
		snapshot_batch.forget(net_id)


func clear() -> void:
	_native.clear()
	if snapshot_batch != null:
		snapshot_batch.clear()


## Drops tracks whose entity is gone, and samples nothing will render.
func prune(live_ids: PackedInt64Array) -> void:
	_native.prune(live_ids)


## The delay drawn with, in snapshots.
func delay_snapshots() -> float:
	return _native.delay_snapshots()


## The delay drawn with, in ticks: the one conversion.
func delay_ticks() -> float:
	return _native.delay_ticks()


func delay_ms() -> float:
	return _native.delay_ms()


## Draws and [method sample] calls with at least two samples to choose between.
func sample_count() -> int:
	return _native.sample_count()


## The render time at or past the newest snapshot. A steady share of [method sample_count] means a buffer too short for the link.
func stall_count() -> int:
	return _native.stall_count()


## The stalls that guessed past the newest snapshot.
func extrapolation_count() -> int:
	return _native.extrapolation_count()


## Entities [method apply_frame] left alone as settled ([member GSNetConfig.skip_settled_interp]).
func settled_count() -> int:
	return _native.settled_count()


## Zeroes the counters above, so a probe can measure one window of its own.
func reset_counts() -> void:
	_native.reset_counts()


func track_count() -> int:
	return _native.track_count()


## The newest sample's tick for [param net_id], -1 when it has none.
func newest_tick(net_id: int) -> int:
	return _native.newest_tick(net_id)


## [param net_id]'s samples, oldest first: fresh [code]{tick, values}[/code] dictionaries, empty without a track.
func track_samples(net_id: int) -> Array:
	return _native.samples(net_id)


## Whether [param net_id] has a track with a sample in it.
func has_track(net_id: int) -> bool:
	return newest_tick(net_id) >= 0


func describe() -> Dictionary:
	var state: PackedFloat64Array = _native.buffer_state()
	return {
		"tracks": track_count(),
		"delay_snapshots": "%.2f" % delay_snapshots(),
		"target_snapshots": "%.2f" % state[0],
		"late_p95_ticks": "%.1f" % state[1],
		"lost_in_window": int(state[2]),
		"delay_ticks": "%.2f" % delay_ticks(),
		"delay_ms": int(delay_ms()),
		"arrival_ms": int(state[3]),
		"jitter_ms": int(state[4]),
		"samples": sample_count(),
		"stalls": stall_count(),
		"extrapolations": extrapolation_count(),
		"native": true,
	}
