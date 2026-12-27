class_name GSNetInterpolator
extends RefCounted

## Renders remote entities smoothly from snapshots that arrive unevenly.
##
## Renders slightly in the past, far enough that the snapshots bracketing the render time have arrived, and interpolates between them. The buffer grows quickly when snapshots arrive late and shrinks slowly, so a good link sees less delay. Lag compensation rewinds by the same amount.

const CHANNEL := "net.interp"

## Samples kept per entity.
##
## Enough to cover the buffer plus a burst of out-of-order arrivals.
const TRACK_CAPACITY := GSNetInterpTrack.CAPACITY

var config: GSNetConfig

## net_id -> GSNetInterpTrack
var _tracks: Dictionary = {}

## Every snapshot tick pushed, sorted, the newest [constant TRACK_CAPACITY]: [method bracket_at].
var _timeline := PackedInt32Array()

## Current delay in SNAPSHOTS, adapted from observed arrival spacing.
##
## Snapshots, converted to ticks in one place only: [method delay_ticks] is the only thing [method sample] subtracts.
var _delay_snapshots: float = 2.0

## Rolling estimate of the gap between arrivals, in milliseconds.
var _arrival_interval_ms: float = 0.0
var _arrival_jitter_ms: float = 0.0
var _last_arrival_ms: int = 0

## Counters a suite and an operator read. [member _samples] is every [method sample] call with two or more samples (the denominator), [member _stalls] the render time at or past the newest snapshot, [member _extrapolations] the subset that guessed past it.
##
## A steady share of either means a buffer too short for the link.
var _samples: int = 0
var _stalls: int = 0
var _extrapolations: int = 0

## Where the buffer is heading, in snapshots; [member _delay_snapshots] is what is drawn with.
##
## Two numbers because growing at once moves every remote player backwards; followed at [constant GROW_RATE] the render time only ever slows down.
var _target_snapshots: float = 2.0

## How fast the drawn buffer may follow its target, in ticks of buffer per tick of time.
## 0.2 means the render timeline runs at 80% speed (or 120%, shrinking) while it moves:
## a remote player slowed for a moment, never one sent backwards.
const GROW_RATE := 0.2

## The last frame's length, from [method advance]: what eases a resumed stream. Zero until
## a host drives frames, which leaves the easing off.
var _frame_elapsed: float = 0.0

## Whether [method advance] has ever been called. Until a host drives the buffer per
## frame it follows its target at once, as it always did, so a host that samples by hand
## and never calls [method advance] is not left on the initial buffer for ever.
var _frame_driven: bool = false

## How late each recent snapshot arrived, in ticks behind the receive timeline, and
## whether a snapshot was missing just before it. See [method note_lateness].
const LATENESS_WINDOW := 64
var _lateness: Array[float] = []
var _lost: Array[bool] = []
var _last_late_tick: int = -1
var _late_fed: bool = false

## GameSpice Sim's native twin of the tracks and of [method apply]'s draw, or null: see
## [member GSNetConfig.sim_interp]. The GDScript tracks mirror it unless [member _native_only].
const NATIVE_CLASS := &"GSSimInterpolator"
## Off for a test or a bench that wants the GDScript path in a process with the library.
static var native_enabled := true
## Fallback for [member GSNetConfig.sim_interp_tracks_only]: false keeps the GDScript tracks beside the native ones in
## every interpolator built afterwards (read once, at construction; the gs-game [code]net_interp_tracks_only[/code] cvar).
static var native_tracks_only := true
var _native: Object = null
## Whether the native interpolator holds the only tracks: no [GSNetInterpTrack] is kept, and
## every read of a track goes to the library.
var _native_only := false
## Whether the library takes a whole frame in one call ([code]apply_all[/code]); an older build
## only has the per-entity [code]apply[/code].
var _native_all := false
## Whether the library repeats a sample in place ([code]push_repeat[/code]); an older build is handed the values.
var _native_repeat := false
## Whether the library keeps each draw for [method drawn_at].
var _native_drawn := false
## The whole-snapshot native decode ([GSNetSnapshotBatch]), or null.
var snapshot_batch: GSNetSnapshotBatch = null

## [method apply_frame] calls, for [member GSNetConfig.skip_settled_interp]; and the entities it left alone.
var _frame: int = 0
var _settled: int = 0


func _init(p_config: GSNetConfig) -> void:
	config = p_config
	_delay_snapshots = config.interpolation_buffer
	_target_snapshots = _delay_snapshots
	if native_enabled and config.sim_interp and ClassDB.class_exists(NATIVE_CLASS):
		_native = ClassDB.instantiate(NATIVE_CLASS)
		_native_all = ClassDB.class_has_method(NATIVE_CLASS, &"apply_all")
		_native_repeat = ClassDB.class_has_method(NATIVE_CLASS, &"push_repeat")
		_native_only = config.sim_interp_tracks_only and native_tracks_only and _native_repeat and ClassDB.class_has_method(NATIVE_CLASS, &"samples")
		if config.skip_settled_interp and ClassDB.class_has_method(NATIVE_CLASS, &"set_settled_skip"):
			_native.set_settled_skip(true)
		_native_cut = ClassDB.class_has_method(NATIVE_CLASS, &"set_teleport_cut")
		if config.lean_interp and ClassDB.class_has_method(NATIVE_CLASS, &"set_lean"):
			_native.set_lean(true)
			_native_drawn = _native_all and ClassDB.class_has_method(NATIVE_CLASS, &"drawn_at")
		snapshot_batch = GSNetSnapshotBatch.create(config, self)


## Whether [method apply] draws in GameSpice Sim's library.
func is_native() -> bool:
	return _native != null


## Whether [method drawn_at] answers: gs-sim draws, with [member GSNetConfig.lean_interp] on.
func keeps_draws() -> bool:
	return _native_drawn


## What the latest [method apply_frame] drew for [param property] of [param net_id], whatever snapshot came since; null when it drew none, or without [method keeps_draws].
func drawn_at(net_id: int, property: StringName) -> Variant:
	return _native.drawn_at(net_id, property) if _native_drawn else null


## Indices into [param net_ids], ascending, of the entities whose position [param property] can be within [param reach_sq] of [param at] (last draw or a newest sample; an unknown id always is): the caller tests those. Null without [method keeps_draws] or on an older library.
func near_ids(net_ids: PackedInt64Array, property: StringName, at: Vector3, reach_sq: float) -> Variant:
	return _native.near_ids(net_ids, property, at, reach_sq) if _native_drawn and _native.has_method(&"near_ids") else null


## [method near_ids] within [param near_sq], each read where a view had it ([method value_between] of [param older] and [param newer], or [method value_at] when [param older] is negative, at [param render_tick])
## and left out farther than [param reach_sq] from [param at]: rows `[index, 1, x, y, z]`, or `[index, 0, 0, 0, 0]` for one with no such reading, which the caller places. Null without [method keeps_draws] or on an older library.
func near_between(net_ids: PackedInt64Array, property: StringName, at: Vector3, near_sq: float, reach_sq: float, older: int, newer: int, render_tick: float, cut: float = 0.0) -> Variant:
	return _native.near_between(net_ids, property, at, near_sq, reach_sq, older, newer, render_tick, cut) if _native_drawn and _native.has_method(&"near_between") else null


## The targets a firing command names, in [param net_ids] order: `[id, tick - older, newer - older]`, with the ease `x, y, z` appended when the last draw sat off its line. [param bodies] is where each stands, [param feet] its [param property] now; docs/native.md lists the ten numbers of [param shot]. Null without [method keeps_draws] or on an older library.
func view_targets(net_ids: PackedInt64Array, bodies: PackedVector3Array, feet: PackedVector3Array, property: StringName, eye: Vector3, aim: Vector3, shot: PackedFloat64Array) -> Variant:
	return _native.view_targets(net_ids, bodies, feet, property, eye, aim, shot) if _native_drawn and _native.has_method(&"view_targets") else null


## [method view_targets] over the living players of [param roster], a gs-sim `GSSimViewRoster` the caller writes when one joins, leaves, dies or comes back. Null without [method keeps_draws] or on an older library.
func view_roster_targets(roster: Object, property: StringName, eye: Vector3, aim: Vector3, shot: PackedFloat64Array) -> Variant:
	return _native.view_roster_targets(roster, property, eye, aim, shot) if _native_drawn and _native.has_method(&"view_roster_targets") else null


## Hands a copy-only [method GSNetBehaviour._net_interpolated] to GameSpice Sim: each frame, inside [method apply_frame], every [param pairs] entry (behaviour -> state property) is copied onto the
## object [param node] reaches through [param chain] (empty: the node), then [code]node.global_position[/code] is set to its [param position]; the hook is not called, nor anything once [param node] is freed.
## False (the hook stays) without a library that can. Never call it from inside the hook (the library is mid-apply there and panics on re-entry): defer it.
func bind_mirror(behaviour: GSNetBehaviour, node: Node3D, chain: PackedStringArray, pairs: Dictionary, position: StringName) -> bool:
	if _native == null or not ClassDB.class_has_method(NATIVE_CLASS, &"bind_mirror"):
		return false
	_native.bind_mirror(behaviour, node, chain, pairs, position)
	return true


## Back to [method GSNetBehaviour._net_interpolated] for [param behaviour].
func unbind_mirror(behaviour: GSNetBehaviour) -> void:
	if _native != null and ClassDB.class_has_method(NATIVE_CLASS, &"unbind_mirror"):
		_native.unbind_mirror(behaviour)


## Behaviours [method bind_mirror] bound (0 without the library).
func mirror_count() -> int:
	return _native.mirror_count() if _native != null and ClassDB.class_has_method(NATIVE_CLASS, &"mirror_count") else 0


## Records a snapshot's values for an entity.
func push(net_id: int, tick: int, values: Dictionary) -> void:
	_match_cut()
	if config.teleport_distance > 0.0 and not (_native_cut and _native_only):
		var held := _teleports.held(config, net_id, tick, values) if _native_only else GSNetTeleportCut.held_from(config, _tracks.get(net_id), tick, values)
		if not held.is_empty():
			_push_raw(net_id, tick - 1, held)
	_push_raw(net_id, tick, values)


## Teleport (respawn) jumps found in the stream, cut to one tick, for a library that keeps the only tracks and cannot cut. See [GSNetTeleportCut].
var _teleports := GSNetTeleportCut.new()
## Whether the library cuts teleports itself, in every push including [member snapshot_batch]'s, and the setting it was last given.
var _native_cut := false
var _cut_distance := 0.0
var _cut_property := &""


## Tells the library of [member GSNetConfig.teleport_distance] and its property, set after this was built or at run time.
func _match_cut() -> void:
	if not _native_cut or (config.teleport_distance == _cut_distance and config.teleport_property == _cut_property):
		return
	_cut_distance = config.teleport_distance
	_cut_property = config.teleport_property
	_native.set_teleport_cut(_cut_property, _cut_distance)


func _push_raw(net_id: int, tick: int, values: Dictionary) -> void:
	if _native_only:
		_native.push(net_id, tick, values)
		_note_timeline(tick)
		return
	if not _tracks.has(net_id):
		_tracks[net_id] = GSNetInterpTrack.new(net_id)

	(_tracks[net_id] as GSNetInterpTrack).push(tick, values)
	if _native != null:
		_native.push(net_id, tick, values)
	_note_timeline(tick)


## [method push] at [param tick] for every entity in [param net_ids] whose state did not change: each gets a sample with its newest sample's values, which is what its
## baseline holds (a read pushes whenever it carries anything to interpolate), without building them again from the behaviours. Returns the ids it could not repeat (no
## earlier sample, or one at this tick or later), for the caller to [method push] the ordinary way.
func push_repeat_batch(net_ids: PackedInt64Array, tick: int) -> PackedInt64Array:
	if _native_only:
		var missed: PackedInt64Array = _native.push_repeat(net_ids, tick)
		if missed.size() < net_ids.size():
			_note_timeline(tick)
		return missed
	var left := PackedInt64Array()
	var done := PackedInt64Array()
	var now := Time.get_ticks_msec()
	for net_id in net_ids:
		var track: GSNetInterpTrack = _tracks.get(net_id)
		if track != null and track.push_repeat(tick, now):
			done.append(net_id)
		else:
			left.append(net_id)
	if done.is_empty():
		return left
	if _native != null:
		var missed := done
		if _native_repeat:
			missed = _native.push_repeat(done, tick)
		for net_id in missed:
			var samples: Array[Dictionary] = (_tracks[net_id] as GSNetInterpTrack).samples
			_native.push(net_id, tick, samples[samples.size() - 1]["values"])
	_note_timeline(tick)
	return left


func _note_timeline(tick: int) -> void:
	var at := _timeline.bsearch(tick)
	if at >= _timeline.size() or _timeline[at] != tick:
		_timeline.insert(at, tick)
		if _timeline.size() > TRACK_CAPACITY:
			_timeline.remove_at(0)


## Notes that a snapshot arrived, for the adaptive buffer.
## Once per snapshot, not per entity: what is measured is how regularly packets land.
func note_arrival() -> void:
	var now := Time.get_ticks_msec()

	if _last_arrival_ms > 0:
		var gap := float(now - _last_arrival_ms)

		if _arrival_interval_ms <= 0.0:
			_arrival_interval_ms = gap
		else:
			# Exponential moving average. Cheap, and it forgets an old connection
			# state at about the right rate.
			_arrival_interval_ms = _arrival_interval_ms * 0.9 + gap * 0.1
			_arrival_jitter_ms = _arrival_jitter_ms * 0.9 \
				+ absf(gap - _arrival_interval_ms) * 0.1

	_last_arrival_ms = now

	# A host that also reports lateness adapts from there, once per arrival.
	if config.adaptive_interpolation and not _late_fed:
		_adapt()


## Notes how late the snapshot for [param tick] arrived: [param received_tick] is the clock's receive timeline once it has seen it ([method GSNetClock.received_tick]), so this is the time the packet spent over the quickest, in ticks.
## The buffer must cover the interval, plus how late packets are, plus one more interval when one goes missing; sizing from arrival gaps alone fell about a third short.
func note_lateness(tick: int, received_tick: int) -> void:
	_late_fed = true
	var period := _snapshot_ticks()

	_lateness.append(maxf(0.0, float(received_tick - tick)))
	# A gap of more than one period before this snapshot is one that never came.
	_lost.append(_last_late_tick >= 0 and float(tick - _last_late_tick) > period * 1.5)
	_last_late_tick = maxi(_last_late_tick, tick)

	if _lateness.size() > LATENESS_WINDOW:
		_lateness.remove_at(0)
		_lost.remove_at(0)

	if config.adaptive_interpolation:
		_adapt()


## The 95th percentile of recent lateness, in ticks.
func _late_ticks() -> float:
	if _lateness.is_empty():
		return 0.0
	var sorted := _lateness.duplicate()
	sorted.sort()
	return sorted[clampi(int(ceilf(0.95 * float(sorted.size() - 1))), 0, sorted.size() - 1)]


## Moves the drawn buffer toward its target by at most [constant GROW_RATE] of the time
## that passed. Called once a frame, before sampling, by
## [method GSNetManager.interpolate_frame].
func advance(elapsed_sec: float) -> void:
	_frame_driven = true
	_frame_elapsed = maxf(0.0, elapsed_sec)
	var period := maxf(1.0, _snapshot_ticks())
	var step := GROW_RATE * maxf(0.0, elapsed_sec) * float(maxi(1, config.tick_rate)) / period
	_delay_snapshots = move_toward(_delay_snapshots, _target_snapshots, step)


## Grows the buffer quickly and shrinks it slowly.
## Asymmetric on purpose: growing late is a visible stall, shrinking late is slightly more latency.
func _adapt() -> void:
	# Lateness alone is enough to size it; the gap estimate needs two arrivals.
	if _arrival_interval_ms <= 0.0 and _lateness.is_empty():
		return

	var interval_ms := _snapshot_ticks() / float(maxi(1, config.tick_rate)) * 1000.0

	# Cover the nominal interval plus two jitter deviations, expressed in snapshots.
	var needed := 1.0 + (_arrival_jitter_ms * 2.0) / maxf(1.0, interval_ms)

	# And, where the host reports it, what lateness says (see [method note_lateness]): one
	# interval to the next snapshot, how late recent ones came, one more if any went missing.
	# Not a tick more for the frame's fraction: that costs every clean link a tick of delay.
	if not _lateness.is_empty():
		var period := maxf(1.0, _snapshot_ticks())
		var ticks := period + _late_ticks()
		if _lost.has(true):
			ticks += period
		needed = maxf(needed, ticks / period)

	needed = clampf(needed, 1.0, 10.0)

	var before := _delay_snapshots

	if needed > _target_snapshots:
		_target_snapshots = needed
	else:
		_target_snapshots = lerpf(_target_snapshots, needed, 0.01)

	if not _frame_driven:
		_delay_snapshots = _target_snapshots

	# Reported on whole snapshots crossed, not on every adjustment: this runs on every arrival
	# and a line per 1% lerp says nothing. A whole snapshot is what the player pays in latency.
	# DEBUG: a state transition, and the answer to "everything remote feels delayed".
	if floori(_delay_snapshots) != floori(before):
		GSLog.debug(CHANNEL, "the interpolation buffer moved", {
			"from": "%.2f snapshots" % before,
			"to": "%.2f snapshots (%.1f ticks)" % [_delay_snapshots, delay_ticks()],
			"jitter": "%.1f ms" % _arrival_jitter_ms,
			"interval": "%.1f ms" % _arrival_interval_ms,
		})


## Interpolated values for an entity at the current render time.
##
## Empty when there is nothing to show yet (one sample cannot be interpolated). [param server_tick] is a float on purpose: a renderer runs between ticks (see [method GSNetManager.interpolate_frame]).
func sample(net_id: int, server_tick: float) -> Dictionary:
	if _native_only:
		return _native.sample(net_id, float(server_tick) - delay_ticks(), config.max_extrapolation_sec * float(config.tick_rate))
	var track: GSNetInterpTrack = _tracks.get(net_id)
	if track == null or track.samples.is_empty():
		return {}

	# Ticks, because [param server_tick] is one. See [member _delay_snapshots].
	var render_tick := float(server_tick) - delay_ticks()

	if track.samples.size() == 1:
		return (track.samples[0]["values"] as Dictionary).duplicate()

	_samples += 1

	# Newer than everything we have: the stream stalled. Extrapolate briefly, then
	# hold — see _extrapolate.
	if render_tick >= float(track.samples[track.samples.size() - 1]["tick"]):
		_stalls += 1
		return _extrapolate(track, render_tick)

	# Older than everything we have. Happens after a long stall or a clock snap;
	# the oldest sample is the best available answer.
	if render_tick <= float(track.samples[0]["tick"]):
		return (track.samples[0]["values"] as Dictionary).duplicate()

	# From the newest back: the render time sits a buffer behind it, a step or two in. The
	# first sample strictly older is the one a scan from the oldest stopped at, ties included.
	for i in range(track.samples.size() - 2, -1, -1):
		var older: Dictionary = track.samples[i]
		var older_tick := float(older["tick"])
		if render_tick <= older_tick:
			continue
		var newer: Dictionary = track.samples[i + 1]
		var newer_tick := float(newer["tick"])

		if render_tick <= newer_tick:
			var span := newer_tick - older_tick
			var alpha := 0.0 if span <= 0.0 else (render_tick - older_tick) / span
			return _blend(
				older["values"], newer["values"], clampf(alpha, 0.0, 1.0), track.angles
			)

	return (track.samples[track.samples.size() - 1]["values"] as Dictionary).duplicate()


## [param property] as drawn at [param render_tick]: the bracketing samples blended, the newest
## past the end, null when unknown or older than the buffer. A jump over [param cut] after it
## is a teleport. Counts nothing, never extrapolates (docs/prediction.md#bumping-a-remote).
func value_at(net_id: int, property: StringName, render_tick: float, cut: float = 0.0) -> Variant:
	if _native_only:
		return _native.value_at(net_id, property, render_tick, cut)
	var track: GSNetInterpTrack = _tracks.get(net_id)
	if track == null or track.is_empty():
		return null
	return track.value_at(property, render_tick, cut)


## The two snapshot ticks [method value_at] blends at [param render_tick] (x older, y newer;
## equal past the newest); (-1, -1) before the oldest. A command carries them so the server
## rewinds between the same two (docs/prediction.md#bumping-a-remote).
func bracket_at(render_tick: float) -> Vector2i:
	if _timeline.is_empty() or render_tick < float(_timeline[0]):
		return Vector2i(-1, -1)
	var last := _timeline.size() - 1
	if render_tick >= float(_timeline[last]):
		return Vector2i(_timeline[last], _timeline[last])
	var at := _timeline.bsearch(ceili(render_tick))
	if float(_timeline[at]) == render_tick:
		return Vector2i(_timeline[at], _timeline[at])
	return Vector2i(_timeline[at - 1], _timeline[at])


## [param property] blended between the samples at exactly [param older_tick] and
## [param newer_tick] ([method bracket_at]) at [param render_tick]; null when either sample is
## missing, or with [param cut] past a teleport as in [method value_at]. Counts nothing.
func value_between(net_id: int, property: StringName, older_tick: int, newer_tick: int, render_tick: float, cut: float = 0.0) -> Variant:
	if _native_only:
		return _native.value_between(net_id, property, older_tick, newer_tick, render_tick, cut)
	var track: GSNetInterpTrack = _tracks.get(net_id)
	if track == null or track.is_empty():
		return null
	return track.value_between(property, older_tick, newer_tick, render_tick, cut)


## Continues past the newest sample, briefly.
##
## Bounded by [member GSNetConfig.max_extrapolation_sec]; past that the entity holds position, since a wrong guess that keeps moving snaps back hard when the stream resumes.
func _extrapolate(track: GSNetInterpTrack, render_tick: float) -> Dictionary:
	var newest: Dictionary = track.samples[track.samples.size() - 1]
	var values: Dictionary = newest["values"]

	var ahead_ticks := render_tick - float(newest["tick"])
	var max_ticks := config.max_extrapolation_sec * float(config.tick_rate)

	if ahead_ticks <= 0.0 or max_ticks <= 0.0 or track.samples.size() < 2:
		return values.duplicate()

	if ahead_ticks > max_ticks:
		return values.duplicate()

	_extrapolations += 1

	return _continue(newest, track.samples[track.samples.size() - 2], render_tick)


## The straight line through [param previous] and [param newest], at [param render_tick]: positions only, none past `max_extrapolation_sec`. What [method _extrapolate] draws, uncounted, so [method _ease_resume] can ask what an extrapolation would have drawn now.
func _continue(newest: Dictionary, previous: Dictionary, render_tick: float) -> Dictionary:
	var values: Dictionary = newest["values"]
	var ahead_ticks := render_tick - float(newest["tick"])
	var max_ticks := config.max_extrapolation_sec * float(config.tick_rate)
	if ahead_ticks <= 0.0 or ahead_ticks > max_ticks:
		return values.duplicate()

	var previous_values: Dictionary = previous["values"]
	var span := float(newest["tick"]) - float(previous["tick"])

	if span <= 0.0:
		return values.duplicate()

	var out := values.duplicate()

	# Linear on position only. Extrapolating a rotation compounds error fast, and
	# extrapolating a discrete value is meaningless.
	for property in values:
		if not previous_values.has(property):
			continue

		var current: Variant = values[property]
		var before: Variant = previous_values[property]

		if current is Vector3 and before is Vector3:
			var velocity := ((current as Vector3) - (before as Vector3)) / span
			out[property] = (current as Vector3) + velocity * ahead_ticks
		elif current is Vector2 and before is Vector2:
			var velocity2 := ((current as Vector2) - (before as Vector2)) / span
			out[property] = (current as Vector2) + velocity2 * ahead_ticks

	return out


## Blends two value sets.
##
## Only continuous types are blended; a bool, string or enum jumps at the midpoint (a blended weapon index is no weapon).
func _blend(older: Dictionary, newer: Dictionary, alpha: float, angles: Dictionary) -> Dictionary:
	var out := {}
	var shared := 0

	for property in newer:
		var to_value: Variant = newer[property]

		if not older.has(property):
			out[property] = to_value
			continue

		shared += 1
		var from_value: Variant = older[property]
		# The common types inline: this runs per remote entity per frame.
		var kind := typeof(from_value)
		if kind == TYPE_FLOAT and typeof(to_value) == TYPE_FLOAT:
			# An angle starts a whole turn over when that makes it the short way round to `to_value`.
			out[property] = lerpf(from_value + snappedf(to_value - from_value, 360.0) if angles.has(property) else from_value, to_value, alpha)
		elif kind == TYPE_VECTOR3 and typeof(to_value) == TYPE_VECTOR3:
			out[property] = (from_value as Vector3).lerp(to_value as Vector3, alpha)
		else:
			out[property] = GSNetInterpTrack.blend_value(from_value, to_value, alpha)

	# Properties present only in the older sample are carried through: a delta only
	# names what changed, so absence means unchanged.
	if shared < older.size():
		for property in older:
			if not out.has(property):
				out[property] = older[property]

	return out


## Applies interpolated values to an entity's behaviours.
##
## Only properties declared [member GSNetVar.interpolate] are written here; the rest were applied when the snapshot arrived.
func apply(identity: GSNetIdentity, server_tick: float) -> void:
	_apply(identity, server_tick, -1)


## [method apply]; with [param frame] at or above 0, the settled skip of [member GSNetConfig.skip_settled_interp].
func _apply(identity: GSNetIdentity, server_tick: float, frame: int) -> void:
	if identity == null or identity.predicted:
		# A predicted entity is driven by prediction, not by interpolation. Writing
		# interpolated state over it would fight the predictor every frame.
		return

	if _native != null:
		_native.apply(identity.net_id, identity.behaviours, server_tick, float(server_tick) - delay_ticks(),
			_frame_elapsed, config.max_extrapolation_sec * float(config.tick_rate),
			config.resume_ease_max, config.resume_ease_sec)
		return

	# The plan first: the blend has to know which floats are angles.
	var track: GSNetInterpTrack = _tracks.get(identity.net_id)
	var behaviours := identity.behaviours
	if track != null and not track.plan_fits(behaviours):
		track.build_plan(behaviours)

	var values := sample(identity.net_id, server_tick)
	if values.is_empty():
		return
	values = _ease_resume(track, values, float(server_tick) - delay_ticks())

	if frame >= 0 and track.drawn_frame == frame - 1 and not track.drawn.is_empty() and track.drawn == values:
		track.drawn_frame = frame
		_settled += 1
		return
	track.drawn = values if frame >= 0 else {}
	track.drawn_frame = frame

	for b in range(behaviours.size()):
		var behaviour := behaviours[b]
		var wrote := false

		for property: StringName in track.plan_props[b]:
			if not values.has(property):
				continue
			behaviour._net_write_property(property, values[property])
			wrote = true

		# Told, not left in the property: a game that copies replicated state from a hook needs
		# this call, or every remote entity moves at the snapshot rate. Truncated for the hook,
		# which is a tick number a game may index with.
		if wrote:
			behaviour._net_interpolated(int(server_tick))


## [method apply] for every entity in [param identities], one frame, drawing the same as calling it per entity. What [method apply] works out per call
## (the render tick, the extrapolation cap, the ease settings) is the same for the whole frame, so the native path works it out once and hands the library
## the whole frame; the GDScript path calls [method apply] per entity. [method GSNetManager.interpolate_frame] calls this.
func apply_frame(identities: Array[GSNetIdentity], server_tick: float) -> void:
	var frame := -1
	if config.skip_settled_interp:
		_frame += 1
		frame = _frame
	if _native == null:
		for identity in identities:
			_apply(identity, server_tick, frame)
		return

	var native := _native
	var render := server_tick - delay_ticks()
	var elapsed := _frame_elapsed
	var max_ticks := config.max_extrapolation_sec * float(config.tick_rate)
	var ease_max := config.resume_ease_max
	var ease_sec := config.resume_ease_sec
	if _native_all:
		# The loop below, predicted check included, in the library: one call a frame.
		native.apply_all(identities, server_tick, render, elapsed, max_ticks, ease_max, ease_sec)
		return
	for identity in identities:
		# As apply: a predicted entity is the predictor's.
		if identity == null or identity.predicted:
			continue
		native.apply(identity.net_id, identity.behaviours, server_tick, render, elapsed, max_ticks,
			ease_max, ease_sec)


## Draws [param values] with what is left of any jump out of an extrapolation added, and notes what this frame extrapolated from. Positions (Vector3, Vector2) only.
##
## The jump is measured exactly: what last frame's extrapolation would draw now, less what is drawn now. Off until a host drives frames ([method advance]), and for a jump the size of a teleport.
func _ease_resume(track: GSNetInterpTrack, values: Dictionary, render_tick: float) -> Dictionary:
	if track == null or _frame_elapsed <= 0.0:
		return values

	var ahead := track.samples.size() >= 2 and render_tick >= float(track.newest_tick())
	var newest: Dictionary = track.samples[track.samples.size() - 1] if ahead else {}

	if not track.ahead_from.is_empty() and (not ahead or newest["tick"] != track.ahead_from[0]["tick"]):
		var was := _continue(track.ahead_from[0], track.ahead_from[1], render_tick)
		for property in values:
			var now: Variant = values[property]
			var then: Variant = was.get(property)
			if (now is Vector3 and then is Vector3) or (now is Vector2 and then is Vector2):
				var jump: Variant = then - now
				var total: Variant = track.offsets.get(property, now * 0.0) + jump
				if total.length() <= config.resume_ease_max:
					track.offsets[property] = total
				else:
					track.offsets.erase(property)

	track.ahead_from.clear()
	if ahead:
		track.ahead_from.append(newest)
		track.ahead_from.append(track.samples[track.samples.size() - 2])

	if track.offsets.is_empty():
		return values

	var keep := exp(-_frame_elapsed / config.resume_ease_sec)
	var out := values.duplicate()
	for property in track.offsets.keys():
		var offset: Variant = track.offsets[property] * keep
		if offset.length() < 0.0005 or not out.has(property):
			track.offsets.erase(property)
			continue
		track.offsets[property] = offset
		out[property] = out[property] + offset
	return out


func forget(net_id: int) -> void:
	_tracks.erase(net_id)
	_teleports.forget(net_id)
	if snapshot_batch != null:
		snapshot_batch.forget(net_id)
	if _native != null:
		_native.forget(net_id)


func clear() -> void:
	_tracks.clear()
	_teleports.clear()
	if snapshot_batch != null:
		snapshot_batch.clear()
	if _native != null:
		_native.clear()
	_timeline.clear()
	_last_arrival_ms = 0
	_arrival_interval_ms = 0.0
	_arrival_jitter_ms = 0.0


## Drops tracks whose entity is gone, and samples nothing will render.
func prune(live_ids: PackedInt64Array) -> void:
	var live := {}
	for net_id in live_ids:
		live[net_id] = true

	for net_id in _tracks.keys():
		if not live.has(net_id):
			_tracks.erase(net_id)
			_teleports.forget(net_id)
			if snapshot_batch != null:
				snapshot_batch.forget(net_id)
	if _native != null:
		_native.prune(live_ids)


## The buffer in snapshots: what [member GSNetConfig.interpolation_buffer] sets and what
## [method _adapt] adjusts.
func delay_snapshots() -> float:
	return _delay_snapshots


## The buffer in TICKS: how far behind its [code]server_tick[/code] [method sample] renders, and the number [method GSNetHistory.client_view_tick] wants as its [code]interpolation_delay_ticks[/code].
func delay_ticks() -> float:
	return _delay_snapshots * _snapshot_ticks()


func delay_ms() -> float:
	return delay_ticks() / float(maxi(1, config.tick_rate)) * 1000.0


## Ticks between two snapshots, as the server actually sends them.
##
## [method GSNetConfig.ticks_per_snapshot] (an integer division), not tick_rate / snapshot_rate.
func _snapshot_ticks() -> float:
	return float(config.ticks_per_snapshot())


## Calls to [method sample] with at least two samples to choose between.
func sample_count() -> int:
	return _samples + (_native.sample_count() as int if _native != null else 0)


## Of those, how many rendered at or past the newest snapshot.
func stall_count() -> int:
	return _stalls + (_native.stall_count() as int if _native != null else 0)


## Of the stalls, how many guessed past the newest snapshot rather than holding it.
func extrapolation_count() -> int:
	return _extrapolations + (_native.extrapolation_count() as int if _native != null else 0)


## Entities [method apply_frame] left alone as settled ([member GSNetConfig.skip_settled_interp]).
func settled_count() -> int:
	return _settled + (_native.settled_count() as int if _native != null and _native.has_method(&"settled_count") else 0)


## Zeroes the counters above, so a probe can measure one window of its own.
func reset_counts() -> void:
	_samples = 0
	_stalls = 0
	_extrapolations = 0
	_settled = 0
	if _native != null:
		_native.reset_counts()


func track_count() -> int:
	return _native.track_count() if _native_only else _tracks.size()


## The newest sample's tick for [param net_id], -1 when it has none.
func newest_tick(net_id: int) -> int:
	if _native_only:
		return _native.newest_tick(net_id)
	var track: GSNetInterpTrack = _tracks.get(net_id)
	return -1 if track == null else track.newest_tick()


## [param net_id]'s samples, oldest first: [code]{tick, values}[/code] dictionaries, empty without a track. With the GDScript
## tracks these are the track's own (read only, and they also carry [code]at_ms[/code]); native-only they are fresh copies.
func track_samples(net_id: int) -> Array:
	if _native_only:
		return _native.samples(net_id)
	var track: GSNetInterpTrack = _tracks.get(net_id)
	return [] if track == null else track.samples


## Whether [param net_id] has a track with a sample in it.
func has_track(net_id: int) -> bool:
	return newest_tick(net_id) >= 0


func describe() -> Dictionary:
	return {
		"tracks": track_count(),
		"delay_snapshots": "%.2f" % _delay_snapshots,
		"target_snapshots": "%.2f" % _target_snapshots,
		"late_p95_ticks": "%.1f" % _late_ticks(),
		"lost_in_window": _lost.count(true),
		"delay_ticks": "%.2f" % delay_ticks(),
		"delay_ms": int(delay_ms()),
		"arrival_ms": int(_arrival_interval_ms),
		"jitter_ms": int(_arrival_jitter_ms),
		"samples": sample_count(),
		"stalls": stall_count(),
		"extrapolations": extrapolation_count(),
		"native": _native != null,
	}
