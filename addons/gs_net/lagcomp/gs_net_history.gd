class_name GSNetHistory
extends RefCounted

## Past positions of every entity, so the server can judge a shot the way the shooter saw it. [b]The
## problem lag compensation solves.[/b] A client renders remote players interpolated into the past —
## one buffer-length behind the server, plus half a round trip of travel time.

const CHANNEL := "net.lagcomp"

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


var config: GSNetConfig

## GameSpice Sim's class that holds the samples and moves the entities, one call per tick or rewind (docs/native.md).
const NATIVE_CLASS := &"GSSimNetHistory"
## Unused: there is one path. Kept for games that still set it.
static var native_enabled := true
## Whether a behaviour script redefines [code]_net_record_history[/code].
static var _adds_extra: Dictionary[Script, bool] = {}

var _native: RefCounted = null

var _rewinds: int = 0
var _refused: int = 0


func _init(p_config: GSNetConfig) -> void:
	config = p_config
	_native = ClassDB.instantiate(NATIVE_CLASS) as RefCounted
	if _native == null:
		GSLog.error(CHANNEL, "GameSpice Sim's library is missing: shots are judged without lag compensation", {"class": NATIVE_CLASS})


## Records the current state of every entity. Called once per snapshot on the server.
## One not in the scene tree is not recorded; a behaviour adds state through [method GSNetBehaviour._net_record_history].
func record(identities: Array[GSNetIdentity], tick: int) -> void:
	if config.enable_lag_compensation and _native != null:
		_native.record_identities(self, identities, tick, config.history_samples())


## The behaviours whose script redefines [code]_net_record_history[/code]: asking the rest is a call each per tick for nothing. The library asks when an entity's number of behaviours changed.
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


## [param net_id] at [param tick], between the two samples around it; null when it was never recorded.
func sample_at(net_id: int, tick: float) -> Sample:
	var row: Array = _native.sample_at(net_id, tick)
	return Sample.new(row[0], row[1], row[2], row[3]) if not row.is_empty() else null


## Moves entities to where they were at [param target_tick]. [b]Must be paired with [method
## restore].[/b] Leaving the world rewound means every subsequent operation that tick — physics, other
## players' shots, the next snapshot — happens in the past.
func rewind(
	identities: Array[GSNetIdentity],
	target_tick: int,
	current_tick: int,
	exclude_net_id: int = 0
) -> GSResult:
	if not config.enable_lag_compensation or _native == null:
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

	var moved: int = _native.rewind_identities(identities, float(clamped_tick), exclude_net_id)
	_rewinds += 1

	return GSResult.success({
		"rewound": moved,
		"tick": clamped_tick,
		"ticks_back": current_tick - clamped_tick,
	})


## Puts every rewound entity back where it was. Safe to call when nothing is rewound, so it can go in a
## deferred block without a guard.
func restore() -> int:
	return _native.restore() if _native != null else 0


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


## Where an entity was at a tick, without moving anything. For tests that do their own maths rather
## than using the physics engine — a hitscan against a capsule, a proximity check.
func position_at(net_id: int, tick: float) -> Variant:
	return _native.position_at(net_id, tick)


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
		_native.forget(net_id)


func clear() -> void:
	restore()
	if _native != null:
		_native.clear()


func is_rewound() -> bool:
	return _native != null and int(_native.rewound()) > 0


func describe() -> Dictionary:
	return {
		"enabled": config.enable_lag_compensation,
		"tracks": _native.track_count() if _native != null else 0,
		"samples": _native.sample_count() if _native != null else 0,
		"max_rewind_ms": int(config.max_rewind_sec * 1000.0),
		"rewinds": _rewinds,
		"clamped": _refused,
		"currently_rewound": _native.rewound() if _native != null else 0,
	}
