class_name GSNetPredictor
extends RefCounted

## Client-side prediction and server reconciliation. [b]Why prediction.[/b] Without it, pressing
## forward does nothing until the input reaches the server and the resulting state comes back — a full
## round trip.
##
## The remembered ticks, the comparison with the server, the rewind, the replay, the corrections being eased and the counters are
## gs-sim's [code]GSSimPredictor[/code]; it calls the behaviours' script hooks. docs/native.md.

const CHANNEL := "net.predict"
const _Statics := preload("../replication/gs_net_behaviour_statics.gd")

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


## Simulates one tick for every predicted entity. Called on the client each tick, after the input for
## that tick has been recorded.
func predict(
	identities: Array[GSNetIdentity],
	tick: int,
	delta: float,
	input: GSNetInput = null
) -> void:
	if config.enable_prediction:
		_native.predict_all(self, config, identities, _Statics.layout_version, tick, delta, input)


## Keeps what [param tick] produced for [param identity], when replays may be skipped.
func _remember(identity: GSNetIdentity, tick: int) -> void:
	_native.remember_now(self, config, identity, _Statics.layout_version, tick)


## Accepts an authoritative state and replays everything since. [param authoritative_values] is what
## the server said for [param server_tick]. The replay only converges if [method _net_simulate] is
## deterministic given input and start state; otherwise the client disagrees with the server every tick.
func reconcile(
	identity: GSNetIdentity,
	server_tick: int,
	authoritative_values: Dictionary,
	input_buffer: GSNetInput.Buffer,
	current_tick: int,
	tick_delta: float
) -> GSResult:
	if not identity.predicted:
		return GSResult.success(0)
	if input_buffer != _buffer or input_buffer.mirror != _native:
		_mirror(input_buffer)
	var out: int = _native.reconcile_now(
		self, config, identity, _Statics.layout_version, server_tick, authoritative_values, current_tick, tick_delta, fixed_now_ms
	)
	if out < 0:
		return GSResult.success(0)
	if out > _TICKS:
		_report(identity.net_id, out)
	return GSResult.success(out & _TICKS)


func _report(net_id: int, out: int) -> void:
	if out & _GAP:
		GSLog.debug(CHANNEL, "replay gap; input history is too short for this latency", {
			"tick": _native.gap_tick(), "history": config.input_history_ticks,
		})
	if out & _SNAPPED:
		GSLog.debug(CHANNEL, "correction snapped", {"net_id": net_id, "error": "%.2f m" % float(_native.last_error())})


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


## The visual offset for an entity, decaying toward zero. A renderer adds this to the entity's
## position.
func visual_offset(net_id: int) -> Vector3:
	return _native.visual_offset(net_id, fixed_now_ms)


func has_pending_correction(net_id: int) -> bool:
	return _native.has_correction(net_id)


func clear() -> void:
	_native.clear()


func forget(net_id: int) -> void:
	_native.forget(net_id)


## Reconciliations skipped because the prediction already matched the server.
func skipped() -> int:
	return _native.skipped()


## Fraction of replays that needed a visible correction. The number that says whether prediction is
## working.
func correction_rate() -> float:
	var replays: int = _native.replays()
	return float(_native.corrections()) / float(replays) if replays > 0 else 0.0


## Reconciliations that replayed, corrections applied and snaps since the start.
func replays() -> int:
	return _native.replays()


func corrections() -> int:
	return _native.corrections()


func snaps() -> int:
	return _native.snaps()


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
