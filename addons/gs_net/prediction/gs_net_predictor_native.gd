extends RefCounted
## gs-sim's [code]GSSimPredictor[/code] behind [GSNetPredictor]: a predicted tick, or a whole reconcile (compare, rewind,
## replay, measure, ease), in one native call that holds the remembered ticks, the inputs and the counters. The behaviours'
## hooks ([code]_net_apply_input[/code], [code]_net_simulate[/code], [code]_net_predicts[/code], [code]_net_state_applied[/code])
## stay script and are called from it. Optional: without the class the script predictor runs alone. docs/native.md.

const CLASS := &"GSSimPredictor"
const CHANNEL := "net.predict"
const _Statics := preload("../replication/gs_net_behaviour_statics.gd")

## [method reconcile]'s answer: replayed ticks in the low 32 bits, then two flags.
const _TICKS := 0xFFFFFFFF
const _GAP := 1 << 32
const _SNAPPED := 1 << 33

## Off for the whole process: for tests and measurements; a game turns it off with [member GSNetConfig.native_predict].
static var enabled := true

var _native: Object
## The input buffer the library mirrors.
var _buffer: GSNetInput.Buffer
## What [method _tune] last sent, in its argument order.
var _tuned := PackedFloat64Array([-1.0, -1.0, -1.0, -1.0, -1.0, -1.0, -1.0])
## net_id -> true: a bind that failed was reported.
var _refused: Dictionary[int, bool] = {}


## The native predictor, or null where it cannot run.
static func create(config: GSNetConfig) -> RefCounted:
	if not enabled or not config.native_predict or not ClassDB.class_exists(CLASS):
		return null
	var made: Object = ClassDB.instantiate(CLASS)
	if made == null:
		return null
	var wrapper := new()
	wrapper._native = made
	return wrapper


func predict(config: GSNetConfig, identities: Array[GSNetIdentity], tick: int, delta: float, input: GSNetInput) -> void:
	_tune(config)
	for identity in identities:
		if not identity.predicted:
			continue
		var count := identity.behaviours.size()
		if not _native.predict(identity.net_id, identity, _Statics.layout_version, count, tick, delta, input) and _bind(identity):
			_native.predict(identity.net_id, identity, _Statics.layout_version, count, tick, delta, input)


## [method GSNetPredictor._remember]: keeps what the properties hold now as [param tick]'s prediction.
func remember(config: GSNetConfig, identity: GSNetIdentity, tick: int) -> void:
	_tune(config)
	var count := identity.behaviours.size()
	if not _native.remember(identity.net_id, identity, _Statics.layout_version, count, tick) and _bind(identity):
		_native.remember(identity.net_id, identity, _Statics.layout_version, count, tick)


## [method GSNetPredictor.reconcile] for a predicted [param identity]. Returns the ticks replayed.
func reconcile(  # perf-lint: allow untyped_array the snapshot's decoded state has mixed types
	config: GSNetConfig,
	identity: GSNetIdentity,
	server_tick: int,
	values: Dictionary,
	buffer: GSNetInput.Buffer,
	current_tick: int,
	delta: float,
	fixed_now_ms: int
) -> int:
	_tune(config)
	if buffer != _buffer or buffer.mirror != _native:
		_mirror(buffer)
	var count := identity.behaviours.size()
	var out: int = _native.reconcile(identity.net_id, identity, _Statics.layout_version, count, server_tick, values, current_tick, delta, fixed_now_ms)
	if out < 0:
		if not _bind(identity):
			return 0
		out = _native.reconcile(identity.net_id, identity, _Statics.layout_version, count, server_tick, values, current_tick, delta, fixed_now_ms)
		if out < 0:
			return 0
	if out > _TICKS:
		_report(config, identity.net_id, out)
	return out & _TICKS


## The two debug lines the script predictor writes.
func _report(config: GSNetConfig, net_id: int, out: int) -> void:
	if out & _GAP:
		GSLog.debug(CHANNEL, "replay gap; input history is too short for this latency", {
			"tick": _native.gap_tick(), "history": config.input_history_ticks,
		})
	if out & _SNAPPED:
		GSLog.debug(CHANNEL, "correction snapped", {"net_id": net_id, "error": "%.2f m" % float(_native.last_error())})


## Hands the config to the library when any of it changed (a cvar at run time).
func _tune(config: GSNetConfig) -> void:
	var keep := config.skip_matching_replays and config.reconcile_once_per_frame
	var t := _tuned
	if t[0] == config.input_history_ticks and t[1] == float(keep) and t[2] == config.reconcile_position_epsilon \
			and t[3] == config.reconcile_smooth_sec and t[4] == config.reconcile_snap_distance \
			and t[5] == config.reconcile_large_ease_sec and t[6] == config.reconcile_large_snap_distance:
		return
	t[0] = config.input_history_ticks
	t[1] = float(keep)
	t[2] = config.reconcile_position_epsilon
	t[3] = config.reconcile_smooth_sec
	t[4] = config.reconcile_snap_distance
	t[5] = config.reconcile_large_ease_sec
	t[6] = config.reconcile_large_snap_distance
	_tuned = t
	_native.tune(config.input_history_ticks, keep, t[2], t[3], t[4], t[5], t[6])


## Makes [param buffer] the one the library mirrors: it gets what the buffer holds now, and every write from here on.
func _mirror(buffer: GSNetInput.Buffer) -> void:
	if _buffer != null and _buffer.mirror == _native:
		_buffer.mirror = null
	_buffer = buffer
	_native.clear_inputs()
	if buffer._acknowledged != null:
		_native.set_acknowledged_input(buffer._acknowledged.tick, buffer._acknowledged)
	for input in buffer._inputs:
		_native.push_input(input.tick, input, buffer.capacity)
	buffer.mirror = _native


## Describes [param identity]'s behaviours to the library: once, and again when [member _Statics.layout_version] moved.
func _bind(identity: GSNetIdentity) -> bool:
	var parts := []  # perf-lint: allow alloc once per predicted entity and layout
	for behaviour in identity.behaviours:
		var rows := []  # perf-lint: allow alloc once per predicted entity and layout
		for declaration in behaviour.net_vars:
			rows.append([declaration.property, declaration, declaration.client_predicts, _rule(declaration)])  # perf-lint: allow alloc once per predicted entity and layout
		parts.append([behaviour, behaviour._native_direct_reads(), behaviour._native_direct_writes(), behaviour.listens_state_applied(), rows])  # perf-lint: allow alloc once per predicted entity and layout
	if _native.bind(identity.net_id, identity, _Statics.layout_version, parts):
		_refused.erase(identity.net_id)
		return true
	if not _refused.has(identity.net_id):
		_refused[identity.net_id] = true
		push_error("GSSimPredictor refused entity %d: a behaviour of it is freed or malformed, so its prediction stands still." % identity.net_id)
	return false


## How the library compares a predicted value of [param declaration] with a received one, as [method GSNetVar.matches]
## does: [code][kind, slack, epsilon, lo, hi, length][/code]. Kind 0 asks [method GSNetVar.matches] itself.
static func _rule(declaration: GSNetVar) -> PackedFloat64Array:
	var kind := 0
	var lo := declaration.min_value
	var hi := declaration.max_value
	match declaration.type:
		GSNetVar.Type.BOOL:
			kind = 1
		GSNetVar.Type.UINT, GSNetVar.Type.INT, GSNetVar.Type.VARINT:
			kind = 2
		GSNetVar.Type.FLOAT:
			kind = 3
		GSNetVar.Type.FLOAT_RANGE:
			kind = 4
		GSNetVar.Type.VECTOR3_RANGE:
			kind = 5
		GSNetVar.Type.VECTOR3_VELOCITY:
			kind = 5
			hi = declaration._max_speed()
			lo = -hi
		GSNetVar.Type.VECTOR3_POSITION:
			kind = 5
			hi = declaration._extent()
			lo = -hi
		GSNetVar.Type.ANGLE:
			kind = 6
		GSNetVar.Type.PACKED_FLOAT32:
			kind = 7
	var slack := maxf(declaration.epsilon, declaration.quantum() * 1.5)
	return PackedFloat64Array([kind, slack, declaration.epsilon, lo, hi, declaration.length])  # perf-lint: allow alloc once per declaration and layout


## [method GSNetPredictor.describe]'s counters, from the library.
func describe(config: GSNetConfig, correction_rate: float) -> Dictionary:  # perf-lint: allow untyped_array a report
	var s: Dictionary = _native.stats()  # perf-lint: allow untyped_array a report
	return {
		"enabled": config.enable_prediction,
		"replays": _native.replays(),
		"skipped": _native.skipped(),
		"last_replay_ticks": _native.last_replay_ticks(),
		"corrections": _native.corrections(),
		"snaps": _native.snaps(),
		"worst_snap": "%.2f m" % float(s["worst_snap"]),
		"correction_rate": "%.1f%%" % (correction_rate * 100.0),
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
