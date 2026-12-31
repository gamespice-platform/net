class_name GSNetInterpolator
extends GSSimNetInterpolatorHost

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
## The whole-snapshot decode ([GSNetSnapshotBatch]).
var snapshot_batch: GSNetSnapshotBatch = null

var _native: Object = null
## Holds the settings the library was last given, so a change at run time (a cvar) reaches it.
var _config_glue: Object = ClassDB.instantiate(&"GSSimNetGlue")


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
	snapshot_batch = GSNetSnapshotBatch.create(config)


## Tells the library of the settings it reads, when one changed. Once per snapshot and frame.
# native-twin: GSSimNetGlue.match_config
func _match_config() -> void:
	_config_glue.match_config(_native, config)


## Whether GameSpice Sim's library is there; nothing is drawn without it.
func is_native() -> bool:
	return _native != null


## Whether [method drawn_at] answers: [member GSNetConfig.lean_interp].
func keeps_draws() -> bool:
	return _native != null and config.lean_interp


## Only when the delay crossed a whole snapshot, which is what the player pays in latency.
func _log_moved() -> void:
	GSLog.debug(CHANNEL, "the interpolation buffer moved", describe())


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
