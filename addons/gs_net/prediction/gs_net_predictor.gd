class_name GSNetPredictor
extends GSSimNetPredictorHost

## Client-side prediction and server reconciliation. [b]Why prediction.[/b] Without it, pressing
## forward does nothing until the input reaches the server and the resulting state comes back — a full
## round trip.
##
## The remembered ticks, the comparison with the server, the rewind, the replay, the corrections being eased and the counters are
## gs-sim's [code]GSSimPredictor[/code]; it calls the behaviours' script hooks. docs/native.md.

var _predict_result: Script = GSResult
var _predict_log: Script = GSLog

const CHANNEL := "net.predict"
const _Statics := preload("../replication/gs_net_behaviour_statics.gd")
var _layout_statics: Script = _Statics

## The library's answer to a reconcile: replayed ticks in the low 32 bits, then two flags.
const _TICKS := 0xFFFFFFFF
const _GAP := 1 << 32
const _SNAPPED := 1 << 33

var config: GSNetConfig

## When 0 or more, the clock easing reads, in milliseconds, instead of the wall clock (tests freeze it).
var fixed_now_ms: int = -1

## gs-sim's [code]GSSimPredictor[/code].
var _native: Object = ClassDB.instantiate(&"GSSimPredictor")
## The input buffer the library mirrors.
var _buffer: GSNetInput.Buffer
## net_id -> true: a bind that failed was reported.
var _refused: Dictionary[int, bool] = {}

var _last_replay_ticks: int:
	get:
		return _native.last_replay_ticks()
var _worst_error: float:
	get:
		return _native.worst_error()
	set(value):
		_native.set_worst_error(value)


func _init(p_config: GSNetConfig) -> void:
	config = p_config


## The counters, for a debug overlay or a log.
func describe() -> Dictionary:  # perf-lint: allow untyped_array a report
	var s: Dictionary = _native.stats()  # perf-lint: allow untyped_array a report
	return {
		"enabled": config.enable_prediction,
		"replays": _native.replays(),
		"skipped": _native.skipped(),
		"last_replay_ticks": _native.last_replay_ticks(),
		"corrections": _native.corrections(),
		"snaps": _native.snaps(),
		"worst_snap": "%.2f m" % float(s["worst_snap"]),
		"correction_rate": "%.1f%%" % (correction_rate() * 100.0),
		"worst_error": "%.3f m" % float(_native.worst_error()),
		"pending": s["pending"],
		"mismatches": s["mismatches"],
		"no_prediction": s["no_prediction"],
		"ticks_jumped": s["ticks_jumped"],
		"ticks_repredicted": s["ticks_repredicted"],
		"replay_gaps": s["replay_gaps"],
		"unpredicted": s["unpredicted"],
		"unpredicted_moves": s["unpredicted_moves"],
		"last_mismatch": s["last_mismatch"],
	}
