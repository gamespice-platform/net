class_name GSNetHistory
extends GSSimNetHistoryHost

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
var _history_sample: Script = Sample
var _history_result: Script = GSResult
var _history_log: Script = GSLog

## GameSpice Sim's class that holds the samples and moves the entities, one call per tick or rewind (docs/native.md).
const NATIVE_CLASS := &"GSSimNetHistory"
## Unused: there is one path. Kept for games that still set it.
static var native_enabled := true
var _native: RefCounted = null

var _rewinds: int = 0
var _refused: int = 0


func _init(p_config: GSNetConfig) -> void:
	config = p_config
	_native = ClassDB.instantiate(NATIVE_CLASS) as RefCounted
	if _native == null:
		GSLog.error(CHANNEL, "GameSpice Sim's library is missing: shots are judged without lag compensation", {"class": NATIVE_CLASS})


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
