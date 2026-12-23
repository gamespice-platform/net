class_name GSNetHistory
extends RefCounted

## Past positions of every entity, so the server can judge a shot the way the shooter saw it. [b]The
## problem lag compensation solves.[/b] A client renders remote players interpolated into the past —
## one buffer-length behind the server, plus half a round trip of travel time.

const CHANNEL := "net.lagcomp"

## A sample's extra state when no behaviour added any: shared and read-only.
const _NO_EXTRA: Dictionary = {}

## One recorded moment for one entity.
class Sample extends RefCounted:
	var tick: int
	var position: Vector3
	var rotation: Quaternion
	## Extra state a game records alongside the transform — a crouch flag changing
	## hitbox height, an animation frame, a vehicle seat.
	var extra: Dictionary

	func _init(
		p_tick: int,
		p_position: Vector3,
		p_rotation: Quaternion,
		p_extra: Dictionary = {}
	) -> void:
		tick = p_tick
		position = p_position
		rotation = p_rotation
		extra = p_extra


## One entity's recorded history, as a ring buffer.
class Track extends RefCounted:
	var net_id: int
	var samples: Array[Sample] = []
	var capacity: int

	func _init(p_net_id: int, p_capacity: int) -> void:
		net_id = p_net_id
		capacity = maxi(2, p_capacity)

	func record(sample: Sample) -> void:
		# Ticks only ever move forward on the authority, so appending keeps the
		# array sorted without a search.
		if not samples.is_empty() and samples[samples.size() - 1].tick >= sample.tick:
			samples[samples.size() - 1] = sample
			return

		samples.append(sample)

		while samples.size() > capacity:
			samples.pop_front()

	## The state at a tick, interpolating between the two recorded around it. Interpolated rather than
	## nearest: at a 20 Hz record rate the nearest sample can be 25 ms wrong, which at running speed is a
	## third of a metre — the difference between a hit and a miss.
	func sample_at(tick: float) -> Sample:
		if samples.is_empty():
			return null

		if tick <= float(samples[0].tick):
			return samples[0]

		var newest := samples[samples.size() - 1]
		if tick >= float(newest.tick):
			return newest

		for i in range(samples.size() - 1):
			var older := samples[i]
			var newer := samples[i + 1]

			if tick >= float(older.tick) and tick <= float(newer.tick):
				var span := float(newer.tick - older.tick)
				if span <= 0.0:
					return older

				var alpha := (tick - float(older.tick)) / span

				return Sample.new(
					int(tick),
					older.position.lerp(newer.position, alpha),
					older.rotation.slerp(newer.rotation, alpha),
					# Extra state is not interpolated: a crouch flag halfway between
					# standing and crouched is neither, and a hitbox built from it
					# would be wrong in both directions.
					(older.extra if alpha < 0.5 else newer.extra)
				)

		return newest

	func oldest_tick() -> int:
		return samples[0].tick if not samples.is_empty() else -1

	func newest_tick() -> int:
		return samples[samples.size() - 1].tick if not samples.is_empty() else -1


var config: GSNetConfig

## net_id -> Track
var _tracks: Dictionary[int, Track] = {}

## Entities currently rewound, so [method restore] can put them back.
var _rewound: Dictionary[int, Dictionary] = {}

## gs-sim's class that holds the samples and moves the entities, one call per tick or rewind (docs/native.md).
const NATIVE_CLASS := &"GSSimNetHistory"
## False keeps every history built afterwards in GDScript.
static var native_enabled := true
## What a subclass may redefine and gs-sim would not call.
const _HOOKS: PackedStringArray = ["record", "_track_for", "rewind", "restore", "position_at", "forget", "clear"]
## Whether a behaviour script redefines [code]_net_record_history[/code].
static var _adds_extra: Dictionary[Script, bool] = {}

## Null runs the script below. When set, [member _tracks] stays empty and [method sample_at] is how to read a sample.
var _native: RefCounted = null
## Kept between calls: the plain entities of one record or rewind, row for row.
var _nodes: Array[Node3D] = []

var _rewinds: int = 0
var _refused: int = 0


func _init(p_config: GSNetConfig) -> void:
	config = p_config
	if native_enabled and ClassDB.class_exists(NATIVE_CLASS) \
			and not GSNativeHooks.overridden(self, GSNetHistory, _HOOKS, "lag compensation history"):
		_native = ClassDB.instantiate(NATIVE_CLASS) as RefCounted


## Records the current state of every entity. Called once per snapshot on the server.
func record(identities: Array[GSNetIdentity], tick: int) -> void:
	if not config.enable_lag_compensation:
		return
	if _native != null:
		_record_native(identities, tick)
		return

	for identity in identities:
		# Not in the world, not recorded.
		if not _in_world(identity):
			continue

		_track_for(identity.net_id).record(
			Sample.new(tick, identity.world_position(), _current_rotation(identity), _extra_of(identity))
		)


## What the behaviours of [param identity] add to its sample. One shared read-only empty until one does.
static func _extra_of(identity: GSNetIdentity) -> Dictionary:  # perf-lint: allow untyped_array games choose the keys
	var extra := _NO_EXTRA
	for behaviour: GSNetBehaviour in _extra_behaviours(identity):
		var contributed := behaviour._net_record_history()
		if contributed.is_empty():
			continue
		if extra.is_read_only():
			extra = contributed.duplicate()  # perf-lint: allow alloc only an entity that adds state
		else:
			extra.merge(contributed, true)
	return extra


## The behaviours whose script redefines [code]_net_record_history[/code]: asking the rest is a call each per tick for nothing.
static func _extra_behaviours(identity: GSNetIdentity) -> Array[GSNetBehaviour]:
	if identity.history_seen != identity.behaviours.size():
		identity.history_seen = identity.behaviours.size()
		identity.history_behaviours.clear()
		for behaviour in identity.behaviours:
			var script: Script = behaviour.get_script()
			if not _adds_extra.has(script):
				_adds_extra[script] = not GSNativeHooks.overrides(script, GSNetBehaviour, ["_net_record_history"]).is_empty()  # perf-lint: allow alloc once per behaviour script
			if _adds_extra[script]:
				identity.history_behaviours.append(behaviour)
	return identity.history_behaviours


func _record_native(identities: Array[GSNetIdentity], tick: int) -> void:
	var ids := PackedInt64Array()
	var capacity := config.history_samples()
	_nodes.clear()
	for identity in identities:
		if not _in_world(identity):
			continue
		if _is_plain(identity) and _extra_behaviours(identity).is_empty():
			ids.append(identity.net_id)
			_nodes.append(identity.entity as Node3D)
			continue
		_native.call(&"record_row", tick, identity.net_id, identity.world_position(), _current_rotation(identity), _extra_of(identity), capacity)  # perf-lint: allow dynamic_call only an entity the script places or that adds state
	_native.call(&"record", tick, ids, _nodes, capacity)  # perf-lint: allow dynamic_call one call records the tick
	_nodes.clear()


## Whether where [param identity] stands is its node's own transform, which gs-sim can read and write.
static func _is_plain(identity: GSNetIdentity) -> bool:
	return identity.entity is Node3D and not identity.is_position_frozen()


## [param net_id] at [param tick], between the two samples around it; null when it was never recorded.
func sample_at(net_id: int, tick: float) -> Sample:
	if _native != null:
		var row: Array = _native.call(&"sample_at", net_id, tick)  # perf-lint: allow all an entity gs-sim cannot place, or a game's own question
		return Sample.new(row[0], row[1], row[2], row[3]) if not row.is_empty() else null
	return (_tracks[net_id] as Track).sample_at(tick) if _tracks.has(net_id) else null


func _track_for(net_id: int) -> Track:
	if not _tracks.has(net_id):
		_tracks[net_id] = Track.new(net_id, config.history_samples())
	return _tracks[net_id]


## Moves entities to where they were at [param target_tick]. [b]Must be paired with [method
## restore].[/b] Leaving the world rewound means every subsequent operation that tick — physics, other
## players' shots, the next snapshot — happens in the past.
func rewind(
	identities: Array[GSNetIdentity],
	target_tick: int,
	current_tick: int,
	exclude_net_id: int = 0
) -> GSResult:
	if not config.enable_lag_compensation:
		return GSResult.fail(
			GSError.CODE_UNSUPPORTED, "Lag compensation is disabled."
		)

	if is_rewound():
		return GSResult.fail(
			GSError.CODE_STATE,
			"The world is already rewound.",
			"restore() before rewinding again"
		)

	var behind := current_tick - target_tick

	if behind < 0:
		return GSResult.fail(
			GSError.CODE_INVALID,
			"Cannot rewind to a future tick.",
			"target %d, current %d" % [target_tick, current_tick]
		)

	# The bound that stops a client claiming an arbitrary latency. A claim past it is
	# clamped rather than refused: a player on a genuinely terrible connection should
	# still get compensation, just not unlimited compensation.
	var max_ticks := config.max_rewind_ticks()
	var clamped_tick := target_tick

	if behind > max_ticks:
		_refused += 1
		clamped_tick = current_tick - max_ticks
		GSLog.debug(
			CHANNEL,
			"rewind clamped to the maximum",
			{"asked": behind, "max": max_ticks}
		)

	var moved := _rewind_native(identities, clamped_tick, exclude_net_id)
	if moved < 0:
		moved = _rewind_script(identities, clamped_tick, exclude_net_id)
	_rewinds += 1

	return GSResult.success({
		"rewound": moved,
		"tick": clamped_tick,
		"ticks_back": current_tick - clamped_tick,
	})


## Rewinds in one gs-sim call. -1, with nothing moved, when an entity needs the script: the order they move in is kept.
func _rewind_native(identities: Array[GSNetIdentity], tick: int, exclude_net_id: int) -> int:
	if _native == null:
		return -1
	var ids := PackedInt64Array()
	_nodes.clear()
	for identity in identities:
		if identity.net_id == exclude_net_id or not _in_world(identity):
			continue
		if not _is_plain(identity):
			_nodes.clear()
			return -1
		ids.append(identity.net_id)
		_nodes.append(identity.entity as Node3D)
	var moved: int = _native.call(&"rewind", ids, _nodes, float(tick))  # perf-lint: allow dynamic_call one call rewinds the world
	_nodes.clear()
	return moved


func _rewind_script(identities: Array[GSNetIdentity], tick: int, exclude_net_id: int) -> int:
	for identity in identities:
		# Out of the world is out of the rewind: setting a global transform on a node
		# outside the tree errors, and there is nothing there for a shot to hit.
		if identity.net_id == exclude_net_id or not _in_world(identity):
			continue

		var sample := sample_at(identity.net_id, float(tick))
		if sample == null:
			continue

		_rewound[identity.net_id] = {"identity": identity, "position": identity.world_position(), "rotation": _current_rotation(identity)}  # perf-lint: allow alloc one per entity a shot moves

		_apply(identity, sample.position, sample.rotation)

	return _rewound.size()


## Puts every rewound entity back where it was. Safe to call when nothing is rewound, so it can go in a
## deferred block without a guard.
func restore() -> int:
	var count := _rewound.size()
	if _native != null:
		count += int(_native.call(&"restore"))

	for net_id in _rewound:
		var entry: Dictionary = _rewound[net_id]
		var identity: GSNetIdentity = entry["identity"]

		# Taken out of the tree between the rewind and here — by the test itself, say
		# a kill that despawns — is left where it is, for the same reason as above.
		if is_instance_valid(identity) and _in_world(identity):
			_apply(identity, entry["position"], entry["rotation"])

	_rewound.clear()
	return count


## Runs [param body] with the world rewound, restoring afterwards. The safe form, and the one to use.
func with_rewind(
	identities: Array[GSNetIdentity],
	target_tick: int,
	current_tick: int,
	exclude_net_id: int,
	body: Callable
) -> Variant:
	var rewound := rewind(identities, target_tick, current_tick, exclude_net_id)

	if not rewound.ok:
		# Still run the test, against the present. A refused rewind should not mean a
		# shot silently does nothing.
		return body.call()

	var result: Variant = body.call()
	restore()
	return result


## Whether an identity's entity is a live node in the scene tree — the only kind whose
## global transform can be read or written without an engine error.
static func _in_world(identity: GSNetIdentity) -> bool:
	if identity == null or identity.entity == null or not is_instance_valid(identity.entity):
		return false

	return (identity.entity as Node).is_inside_tree()


static func _current_rotation(identity: GSNetIdentity) -> Quaternion:
	if identity.entity is Node3D:
		return (identity.entity as Node3D).global_basis.get_rotation_quaternion()
	return Quaternion.IDENTITY


static func _apply(
	identity: GSNetIdentity,
	position: Vector3,
	rotation: Quaternion
) -> void:
	var entity := identity.entity

	if entity is Node3D:
		var node := entity as Node3D
		node.global_position = position
		node.global_basis = Basis(rotation)
	elif entity is Node2D:
		(entity as Node2D).global_position = Vector2(position.x, position.y)


## Where an entity was at a tick, without moving anything. For tests that do their own maths rather
## than using the physics engine — a hitscan against a capsule, a proximity check.
func position_at(net_id: int, tick: float) -> Variant:
	if _native != null:
		return _native.call(&"position_at", net_id, tick)  # perf-lint: allow dynamic_call a game's own question
	var sample := sample_at(net_id, tick)
	return sample.position if sample != null else null


## The tick a client was rendering, given its ping and the interpolation delay. What a shot should be
## judged against: the client saw the world half a round trip ago, delayed by its own interpolation
## buffer on top.
func client_view_tick(
	current_tick: int,
	rtt_ms: float,
	interpolation_delay_ticks: float
) -> int:
	var latency_ticks := (rtt_ms * 0.5) / 1000.0 * float(config.tick_rate)
	return current_tick - int(roundf(latency_ticks + interpolation_delay_ticks))


func forget(net_id: int) -> void:
	if _native != null:
		_native.call(&"forget", net_id)  # perf-lint: allow dynamic_call once per entity that leaves
	_tracks.erase(net_id)
	_rewound.erase(net_id)


func clear() -> void:
	restore()
	if _native != null:
		_native.call(&"clear")
	_tracks.clear()


func is_rewound() -> bool:
	return not _rewound.is_empty() or (_native != null and int(_native.call(&"rewound")) > 0)  # perf-lint: allow dynamic_call once per rewind


func describe() -> Dictionary:
	var samples := 0
	var tracks := _tracks.size()
	var rewound := _rewound.size()
	if _native != null:
		samples = _native.call(&"sample_count")
		tracks = _native.call(&"track_count")
		rewound += int(_native.call(&"rewound"))
	for net_id in _tracks:
		samples += (_tracks[net_id] as Track).samples.size()

	return {
		"enabled": config.enable_lag_compensation,
		"tracks": tracks,
		"samples": samples,
		"max_rewind_ms": int(config.max_rewind_sec * 1000.0),
		"rewinds": _rewinds,
		"clamped": _refused,
		"currently_rewound": rewound,
	}
