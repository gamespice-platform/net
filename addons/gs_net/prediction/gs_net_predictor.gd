class_name GSNetPredictor
extends RefCounted

## Client-side prediction and server reconciliation. [b]Why prediction.[/b] Without it, pressing
## forward does nothing until the input reaches the server and the resulting state comes back — a full
## round trip.

const CHANNEL := "net.predict"
## The default for a [member _predicted] lookup that only reads: shared and read-only.
const _EMPTY := {}

var config: GSNetConfig

const _Native := preload("gs_net_predictor_native.gd")
## gs-sim's predictor, when it runs this one's state and loop ([member GSNetConfig.native_predict]); null for the script below.
## Chosen once, at the first tick or reconcile: the two never share an entity's history.
var _native: _Native
var _chosen := false

## net_id -> {offset: Vector3, at_ms: int}
##
## Outstanding visual corrections being eased out.
var _corrections: Dictionary[int, Dictionary] = {}

## When 0 or more, the clock easing reads, in milliseconds, instead of the wall clock (tests freeze it).
var fixed_now_ms: int = -1

var _replays: int = 0:
	get:
		return _replays if _native == null else _native._native.replays()
var _corrections_applied: int = 0:
	get:
		return _corrections_applied if _native == null else _native._native.corrections()
var _snaps: int = 0:
	get:
		return _snaps if _native == null else _native._native.snaps()
var _worst_snap: float = 0.0
var _last_replay_ticks: int = 0:
	get:
		return _last_replay_ticks if _native == null else _native._native.last_replay_ticks()
var _worst_error: float = 0.0:
	get:
		return _worst_error if _native == null else _native._native.worst_error()
	set(value):
		_worst_error = value
		if _native != null:
			_native._native.set_worst_error(value)
var _skipped: int = 0:
	get:
		return _skipped if _native == null else _native._native.skipped()

## Why a reconcile could not be skipped: property name -> count, plus [code]&"(no prediction)"[/code]
## for a server tick this client never remembered predicting. The first property that differed
## is the one counted. What says which part of a game's state the prediction gets wrong.
var _mismatches: Dictionary = {}
## Why there was no prediction for a server tick: [code]unpredicted[/code] the entity was not predicting
## at its last reconcile (a dead player; not a mismatch, see [method _predicted_matches]), and the rest
## the [code]&"(no prediction)"[/code] mismatch split: [code]repeat[/code] a tick already reconciled,
## [code]none_kept[/code] nothing remembered for the entity at all, [code]ahead[/code] the server tick
## is past the newest tick this client predicted, [code]forgotten[/code] older than every remembered tick
## (acknowledged or out of the history), [code]hole[/code] between remembered ticks.
var _no_prediction: Dictionary[StringName, int] = {}
## Ticks [method predict] jumped over (the clock moved forward more than one tick) and ticks it predicted
## again (the clock moved back), per entity summed.
var _ticks_jumped := 0
var _ticks_repredicted := 0
## Replays that stopped at a tick with no input ([member GSNetConfig.input_history_ticks] too short).
var _replay_gaps := 0
## Reconciles that rewound and did not replay, because the entity was not predicting
## (GSNetBehaviour._net_predicts).
var _unpredicted := 0
## net_id -> whether its last reconcile left it predicting. A reconcile from a state that was not
## a prediction (a dead player the server respawned) moves it, but is not a misprediction.
var _was_predicting: Dictionary[int, bool] = {}
## Reconciles that moved an entity from a state it was not predicting: counted apart.
var _unpredicted_moves := 0
## The newest of them, with both values: whether a mismatch is a real divergence or a
## rounding one is the first question and the counts cannot answer it.
var _last_mismatch: Dictionary = {}

## net_id -> {tick: {property: value}}: what each predicted tick produced, for
## [member GSNetConfig.skip_matching_replays]. Trimmed to the unacknowledged window.
var _predicted: Dictionary[int, Dictionary] = {}

## The two snapshots of what a reconciled entity showed, before and after: refilled by every
## [method reconcile] rather than made anew, as nothing keeps them past it.
var _visual_before: Dictionary[String, Variant] = {}
var _visual_after: Dictionary[String, Variant] = {}

## Value dictionaries [method _drop_tick] took out of [member _predicted], for [method _remember]
## to refill. At most [constant _SPARE_VALUES_MAX]; the rest are let go.
var _spare_values: Array[Dictionary] = []
const _SPARE_VALUES_MAX := 256

## net_id -> the newest tick [method predict] simulated it for, where a replay stops.
var _last_predicted: Dictionary[int, int] = {}

## net_id -> the newest server tick [method reconcile] took for it.
var _last_reconciled: Dictionary[int, int] = {}
## What [member _last_reconciled] held for the entity being reconciled, before this reconcile.
var _reconciled_before := -1


func _init(p_config: GSNetConfig) -> void:
	config = p_config


## Whether gs-sim's predictor runs this one, choosing on the first call.
func _uses_native() -> bool:
	if not _chosen:
		_chosen = true
		_native = _Native.create(config)
	return _native != null


## Simulates one tick for every predicted entity. Called on the client each tick, after the input for
## that tick has been recorded.
func predict(
	identities: Array[GSNetIdentity],
	tick: int,
	delta: float,
	input: GSNetInput = null
) -> void:
	if not config.enable_prediction:
		return
	if _uses_native():
		_native.predict(config, identities, tick, delta, input)
		return

	for identity in identities:
		if not identity.predicted:
			continue

		for behaviour in identity.behaviours:
			if input != null:
				behaviour._net_apply_input(input, tick)
			behaviour._net_simulate(tick, delta)
		var last: int = _last_predicted.get(identity.net_id, -1)
		if last >= 0:
			if tick > last + 1:
				_ticks_jumped += tick - last - 1
			elif tick <= last:
				_ticks_repredicted += 1
		_last_predicted[identity.net_id] = tick
		_remember(identity, tick)


## Keeps what [param tick] produced for [param identity], when replays may be skipped.
func _remember(identity: GSNetIdentity, tick: int) -> void:
	if _uses_native():
		_native.remember(config, identity, tick)
		return
	if not config.skip_matching_replays or not config.reconcile_once_per_frame:
		return
	var ticks: Dictionary = _predicted.get(identity.net_id, _EMPTY)
	if ticks.is_read_only():
		ticks = {}  # perf-lint: allow alloc once per predicted entity, kept until it is forgotten
		_predicted[identity.net_id] = ticks
	# A tick predicted again (a replay) refills its own dictionary; a new one takes one the
	# history bound dropped: a dictionary per predicted entity per tick otherwise.
	var values := ticks.get(tick, _EMPTY) as Dictionary
	if not values.is_read_only():
		values.clear()
	elif not _spare_values.is_empty():
		values = _spare_values.pop_back()
	else:
		values = {}  # perf-lint: allow alloc only until the spare pool holds one history's worth
	# Only what [method _predicted_matches] compares: a property the client does not predict was read,
	# stored and never looked at again, which was most of a player's declarations every predicted tick.
	for behaviour in identity.behaviours:
		for declaration in behaviour.net_vars:
			if declaration.client_predicts:
				values[declaration.property] = behaviour._net_read_property(declaration.property)
	ticks[tick] = values
	# Bounded by the input history: an older tick could never be replayed from anyway.
	var oldest := tick - config.input_history_ticks
	if ticks.size() > config.input_history_ticks:
		for t: int in ticks.keys():
			if t < oldest:
				_drop_tick(identity.net_id, t)


## Erases tick [param t] of [param net_id] from [member _predicted], keeping its dictionary for
## [method _remember] to refill.
func _drop_tick(net_id: int, t: int) -> void:
	var ticks := _predicted[net_id] as Dictionary
	var values := ticks[t] as Dictionary
	ticks.erase(t)
	if _spare_values.size() < _SPARE_VALUES_MAX:
		values.clear()
		_spare_values.append(values)


## Whether the server's [param values] for [param server_tick] are what this client
## predicted for that tick, every property it predicts ([member GSNetVar.client_predicts]).
func _predicted_matches(identity: GSNetIdentity, server_tick: int, values: Dictionary) -> bool:
	var ticks: Dictionary = _predicted.get(identity.net_id, _EMPTY)
	var mine: Dictionary = ticks.get(server_tick, _EMPTY)
	if mine.is_empty():
		# [b]A player who was dead is not a misprediction.[/b] An entity that was not predicting at its last
		# reconcile ([method GSNetBehaviour._net_predicts], a dead player) had every remembered tick past it
		# dropped there, so the next snapshot always finds nothing; that reconcile rewinds and replays
		# nothing. Counted under no_prediction, not as a mismatch: 518 of 524 "(no prediction)" in a 127-bot
		# game-fatal-contact bench were this, and read as the prediction failing.
		if _note_no_prediction(identity.net_id, server_tick) != &"unpredicted":
			_note_mismatch(&"(no prediction)")
		return false
	var compared := 0
	for behaviour in identity.behaviours:
		for declaration in behaviour.net_vars:
			if not declaration.client_predicts or not values.has(declaration.property):
				continue
			if not mine.has(declaration.property):
				_note_mismatch(declaration.property)
				return false
			if not declaration.matches(mine[declaration.property], values[declaration.property]):
				_note_mismatch(declaration.property)
				_last_mismatch = {"tick": server_tick, "property": declaration.property,
					"predicted": mine[declaration.property], "received": values[declaration.property]}
				return false
			compared += 1
	return compared > 0


func _note_mismatch(property: StringName) -> void:
	_mismatches[property] = int(_mismatches.get(property, 0)) + 1


## Counts why [param server_tick] had nothing remembered ([member _no_prediction]), and returns the reason.
func _note_no_prediction(net_id: int, server_tick: int) -> StringName:
	var ticks := _predicted.get(net_id, _EMPTY) as Dictionary
	var why := &"hole"
	if not bool(_was_predicting.get(net_id, true)):
		why = &"unpredicted"
	elif server_tick <= _reconciled_before:
		why = &"repeat"
	elif ticks.is_empty():
		why = &"none_kept"
	elif server_tick > int(_last_predicted.get(net_id, -1)):
		why = &"ahead"
	else:
		var oldest := server_tick
		for t: int in ticks:
			oldest = mini(oldest, t)
		if server_tick <= oldest:
			why = &"forgotten"
	_no_prediction[why] = _no_prediction.get(why, 0) + 1
	return why


## Drops the remembered ticks up to [param through]: acknowledged, never compared again.
func _forget_through(net_id: int, through: int) -> void:
	var ticks: Dictionary = _predicted.get(net_id, _EMPTY)
	for t: int in ticks.keys():
		if t <= through:
			_drop_tick(net_id, t)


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
	if _uses_native():
		return GSResult.success(_native.reconcile(
			config, identity, server_tick, authoritative_values, input_buffer, current_tick, tick_delta, fixed_now_ms
		))
	_reconciled_before = _last_reconciled.get(identity.net_id, -1)
	_last_reconciled[identity.net_id] = maxi(_reconciled_before, server_tick)

	# The prediction already reached this state: a rewind and a replay would compute what the entity
	# holds now. See GSNetConfig.skip_matching_replays.
	if config.skip_matching_replays and config.reconcile_once_per_frame \
			and _predicted_matches(identity, server_tick, authoritative_values):
		# [b]The properties hold the prediction again; the game's simulation does not.[/b] Reading the
		# snapshot ran `_net_state_applied` with the server's state (that hook is where every game rewinds
		# its simulation, by copying the properties into it).
		for behaviour in identity.behaviours:
			behaviour._net_state_applied(server_tick)
		_forget_through(identity.net_id, server_tick)
		_was_predicting[identity.net_id] = true
		_skipped += 1
		_last_replay_ticks = 0
		return GSResult.success(0)

	# What the client currently shows, before rewinding. Needed to measure the
	# correction so it can be eased rather than snapped.
	var before := _capture_visual(identity, _visual_before)

	# 1. Rewind: adopt the server's state wholesale.
	var applied := 0
	for behaviour in identity.behaviours:
		for declaration in behaviour.net_vars:
			if not authoritative_values.has(declaration.property):
				continue
			behaviour._net_write_property(
				declaration.property, authoritative_values[declaration.property]
			)
			applied += 1

	if applied == 0:
		# Nothing the server has ever said about this entity: no state has arrived for it yet, so there is
		# nothing to rewind to and leaving the prediction alone is correct.
		return GSResult.success(0)

	# 2. Replay every input the server has not confirmed yet, unless nothing of the entity
	# would simulate (GSNetBehaviour._net_predicts): then the rewound state is the answer.
	var replayed := 0
	var replay_tick := server_tick + 1
	# Never past the newest predicted tick: a client that moves its clock and then reconciles
	# (predict_tick flushes first) would replay the tick it is about to predict, playing it twice.
	var through := mini(current_tick, int(_last_predicted.get(identity.net_id, current_tick)))
	var predicting := false
	for behaviour in identity.behaviours:
		if behaviour._net_predicts():
			predicting = true
			break
	if not predicting:
		_unpredicted += 1
	var from_prediction: bool = _was_predicting.get(identity.net_id, true)
	_was_predicting[identity.net_id] = predicting

	while predicting and replay_tick <= through:
		var input := input_buffer.peek(replay_tick)

		# [b]A hole is not a gap.[/b] A tick with no input, but older and newer ones in the buffer, is a
		# tick the client never generated a command for -- its clock jumped forward over it (`GSNetClock`'s
		# catch-up) -- and the server ran it on the player's previous command.
		if input == null:
			var previous := input_buffer.latest_before(replay_tick)
			# A hole has inputs on BOTH sides. Past the newest input are ticks this client has not played yet
			# (a lockstep host reconciles before it records the tick), and replaying those on the last command
			# predicted them twice: game-fatal-contact's headless_net push check went 0.2 m -> 1.5 m off the server.
			if previous != null and not input_buffer.since(replay_tick + 1).is_empty():
				input = previous

		# A missing input means the client discarded it — the buffer is too short
		# for this latency. Simulating with no input diverges, so stop and let the
		# next snapshot correct it rather than compounding the error.
		if input == null and replay_tick < through:
			GSLog.debug(
				CHANNEL,
				"replay gap; input history is too short for this latency",
				{
					"tick": replay_tick,
					"history": config.input_history_ticks,
				}
			)
			_replay_gaps += 1
			break

		# Put the tick's own input back before simulating it.
		if input != null:
			for behaviour in identity.behaviours:
				behaviour._net_apply_input(input, replay_tick)

		for behaviour in identity.behaviours:
			behaviour.net_replaying = true
			behaviour._net_simulate(replay_tick, tick_delta)
			behaviour.net_replaying = false
		# The replay is the prediction now; what the first pass remembered is not.
		_remember(identity, replay_tick)

		replayed += 1
		replay_tick += 1

		# Bounded so a client that fell far behind cannot spend an unbounded frame
		# catching up — which would make it fall further behind.
		if replayed > config.input_history_ticks:
			break

	_replays += 1
	_last_replay_ticks = replayed
	if config.skip_matching_replays:
		_forget_through(identity.net_id, server_tick)
		# A replay that stopped short left the ticks after it as the old prediction had them.
		var ticks: Dictionary = _predicted.get(identity.net_id, _EMPTY)
		for t: int in ticks.keys():
			if t >= replay_tick:
				_drop_tick(identity.net_id, t)

	# 3. Measure how wrong the prediction was.
	var after := _capture_visual(identity, _visual_after)
	var error := _visual_error(before, after)

	if not from_prediction:
		if error > config.reconcile_position_epsilon:
			_unpredicted_moves += 1
	else:
		_worst_error = maxf(_worst_error, error)
		if error > config.reconcile_position_epsilon:
			_corrections_applied += 1

	# [b]Every move a reconciliation makes is eased, not only the ones it counts.[/b] The epsilon decides
	# what is a misprediction worth reporting; it is not a size below which a jump is invisible.
	if error > 0.0:
		_begin_correction(identity, before, after, error)

	return GSResult.success(replayed)


## The error above which a correction snaps: the large limit while large errors are eased.
func _snap_limit() -> float:
	if config.reconcile_large_ease_sec > 0.0:
		return maxf(config.reconcile_snap_distance, config.reconcile_large_snap_distance)
	return config.reconcile_snap_distance


## Seconds to ease an offset of [param size] metres: the long ease only above the old snap distance.
func _ease_sec(size: float) -> float:
	if size > config.reconcile_snap_distance and config.reconcile_large_ease_sec > 0.0:
		return config.reconcile_large_ease_sec
	return config.reconcile_smooth_sec


## Records the offset to ease out, or snaps when it is too large.
func _begin_correction(
	identity: GSNetIdentity,
	before: Dictionary,
	after: Dictionary,
	error: float
) -> void:
	var limit := _snap_limit()
	if error > limit:
		# Too far to hide. A correction this size means the prediction was wrong
		# about something structural — a teleport, a respawn, a collision the client
		# never saw — and easing across it drags the entity through geometry.
		_snaps += 1
		_worst_snap = maxf(_worst_snap, error)
		_corrections.erase(identity.net_id)

		GSLog.debug(
			CHANNEL,
			"correction snapped",
			{"net_id": identity.net_id, "error": "%.2f m" % error}
		)
		return

	var position_before: Vector3 = before.get("position", Vector3.ZERO)
	var position_after: Vector3 = after.get("position", Vector3.ZERO)

	# [b]Added to what is still being eased, not put in its place.[/b] A renderer draws the entity plus
	# [method visual_offset]; replacing an offset that has not finished decaying moves the drawing by
	# whatever was left of it, which is the very jump this exists to hide.
	var offset := visual_offset(identity.net_id) + (position_before - position_after)

	if offset.length() > limit:
		_corrections.erase(identity.net_id)
		return

	_corrections[identity.net_id] = {
		# The entity is left where the server says it is, and the renderer is
		# offset by the difference — which then decays to zero. The simulation
		# stays authoritative while the visuals catch up.
		"offset": offset,
		"at_ms": _now_ms(),
		"sec": _ease_sec(offset.length()),
	}


## The visual offset for an entity, decaying toward zero. A renderer adds this to the entity's
## position.
func visual_offset(net_id: int) -> Vector3:
	if _native != null:
		return _native._native.visual_offset(net_id, fixed_now_ms)
	if not _corrections.has(net_id):
		return Vector3.ZERO

	var correction: Dictionary = _corrections[net_id]
	var elapsed := float(_now_ms() - int(correction["at_ms"])) / 1000.0

	var sec: float = correction.get("sec", config.reconcile_smooth_sec)
	if sec <= 0.0 or elapsed >= sec:
		_corrections.erase(net_id)
		return Vector3.ZERO

	var remaining := 1.0 - (elapsed / sec)

	# Eased rather than linear: a linear decay has a visible corner at the end,
	# where the correction stops moving all at once.
	return (correction["offset"] as Vector3) * (remaining * remaining)


func _now_ms() -> int:
	return fixed_now_ms if fixed_now_ms >= 0 else Time.get_ticks_msec()


func has_pending_correction(net_id: int) -> bool:
	if _native != null:
		return _native._native.has_correction(net_id)
	return _corrections.has(net_id)


## Fills [param out] (one of the two reused buffers, [member _visual_before] and [member _visual_after])
## with what [param identity] shows now, and returns it.
func _capture_visual(identity: GSNetIdentity, out: Dictionary) -> Dictionary:
	out.clear()
	out["position"] = identity.world_position()

	if identity.entity is Node3D:
		out["rotation"] = (identity.entity as Node3D).global_basis.get_rotation_quaternion()

	return out


static func _visual_error(before: Dictionary, after: Dictionary) -> float:
	var a: Vector3 = before.get("position", Vector3.ZERO)
	var b: Vector3 = after.get("position", Vector3.ZERO)
	return a.distance_to(b)


func clear() -> void:
	if _native != null:
		_native._native.clear()
	_corrections.clear()
	_was_predicting.clear()
	_predicted.clear()
	_last_reconciled.clear()


func forget(net_id: int) -> void:
	if _native != null:
		_native._native.forget(net_id)
	_corrections.erase(net_id)
	_was_predicting.erase(net_id)
	_predicted.erase(net_id)
	_last_predicted.erase(net_id)
	_last_reconciled.erase(net_id)


## Reconciliations skipped because the prediction already matched the server.
func skipped() -> int:
	return _skipped


## Fraction of replays that needed a visible correction. The number that says whether prediction is
## working.
func correction_rate() -> float:
	if _replays == 0:
		return 0.0
	return float(_corrections_applied) / float(_replays)


func describe() -> Dictionary:
	if _native != null:
		return _native.describe(config, correction_rate())
	return {
		"enabled": config.enable_prediction,
		"replays": _replays,
		"skipped": _skipped,
		"last_replay_ticks": _last_replay_ticks,
		"corrections": _corrections_applied,
		"snaps": _snaps,
		"worst_snap": "%.2f m" % _worst_snap,
		"correction_rate": "%.1f%%" % (correction_rate() * 100.0),
		"worst_error": "%.3f m" % _worst_error,
		"pending": _corrections.size(),
		"mismatches": _mismatches.duplicate(),
		"no_prediction": _no_prediction.duplicate(),
		"ticks_jumped": _ticks_jumped,
		"ticks_repredicted": _ticks_repredicted,
		"replay_gaps": _replay_gaps,
		"unpredicted": _unpredicted,
		"unpredicted_moves": _unpredicted_moves,
		"last_mismatch": _last_mismatch.duplicate(),
	}
