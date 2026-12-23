class_name GSNetSnapshotBatch
extends RefCounted
## GameSpice Sim's native snapshot batch ([code]GSSimSnapshotBatch[/code]): a client's whole-snapshot decode and push in one call, for remote entities whose per-entity work is data only. It does what [method GSNetManager._apply_entity] does for a remote one: decodes each behaviour's state into its properties and [code]_baseline[/code], calls [code]_net_state_applied[/code] (only where a value changed, with [member GSNetConfig.skip_unchanged_state_applied]), and pushes the interpolated values to [code]GSSimInterpolator[/code] (and to the GDScript track, when the interpolator keeps one).
## A predicted entity is held too with [member GSNetConfig.reconcile_once_per_frame] (API 44): its state is read under the prediction and the server's values wait in [method take_predicted] for the reconcile. [method apply_tail] does a part's list of unchanged entities the same way.
## An entity it does not hold (not seen yet, or with a change handler, a script-read declaration or [member GSNetBehaviour.batch_writes] off) and any body it cannot decode the script's way is left to the script, so errors, logs and counters stay the script's. Optional like [GSNetSimCodec]: without gs-sim, with [member GSNetConfig.snapshot_batch] off, or without its interpolator, the per-entity loop runs alone. docs/native.md.

const CLASS := &"GSSimSnapshotBatch"

## Off for the whole process: for tests and measurements; a game turns it off with [member GSNetConfig.snapshot_batch].
static var enabled := true

var _native: Object
## net_id -> true: an entity that can never be held, not asked again until it is forgotten.
var _never := {}
## The arguments of [code]apply[/code], kept: ([code]bit, end bit, entities, id bits, tick[/code]).
var _args := PackedInt64Array([0, 0, 0, 0, 0])
## The arguments of [code]apply_tail[/code], kept: ([code]bit, end bit, id bits, tick, mark, most ids[/code]).
var _tail_args := PackedInt64Array([0, 0, 0, 0, 0, 0])
## Whether the library takes a row's sixth element, [member GSNetBehaviour.state_applied_every_snapshot] (and skips unchanged hooks).
var _always_rows := false
## Whether the library takes a row's seventh element, [member GSNetBehaviour.state_groups], and writes [member GSNetBehaviour._changed_groups].
var _group_rows := false
## The [member GSNetConfig.skip_unchanged_state_applied] the library was last given, so a change at run time (a cvar) reaches it.
var _skip := false
## Whether the library has [code]bind_state_mirror[/code], and the [member GSNetConfig.state_mirrors] it was last given.
var _mirrors := false
var _mirrors_on := true
## Whether the library holds predicted entities and reads the unchanged list, and whether it was last told to apply the predicted ones.
var _predicts := false
var _predicts_on := false
## Whether the last [method apply] or [method apply_tail] left anything in [method take_predicted].
var predicted_waiting := false


## A batch for [param interpolator] (which must draw natively), or null where it cannot run.
static func create(config: GSNetConfig, interpolator: GSNetInterpolator) -> GSNetSnapshotBatch:
	if not enabled or not config.snapshot_batch or not config.sim_codec:
		return null
	if not interpolator.is_native() or not ClassDB.class_exists(CLASS):
		return null
	var batch := GSNetSnapshotBatch.new()
	batch._native = ClassDB.instantiate(CLASS)
	if batch._native == null:
		return null
	# A library older than the skip calls every hook, as the script did before API 26.
	batch._always_rows = batch._native.has_method(&"set_skip_unchanged_hooks")
	if batch._always_rows:
		batch._skip = config.skip_unchanged_state_applied
		batch._native.set_skip_unchanged_hooks(batch._skip)
	batch._mirrors = batch._native.has_method(&"bind_state_mirror")
	batch._group_rows = batch._always_rows and batch._native.has_method(&"takes_state_groups")
	batch._predicts = batch._group_rows and batch._native.has_method(&"apply_tail")
	return batch


## Applies entities of [param reader]'s snapshot at [param tick] for [param interpolator] (which holds the batch, so the batch keeps no reference to it) until one is not the batch's. Returns how many of [param left] are still to read, the reader at the first of them.
func apply(interpolator: GSNetInterpolator, reader: GSNetReader, left: int, tick: int) -> int:
	predicted_waiting = false
	_match_config(interpolator.config)
	interpolator._match_cut()
	var args := _args
	args[0] = reader._bit_pos
	args[1] = reader._end_bits
	args[2] = left
	args[3] = GSNetRegistry.ID_BITS
	args[4] = tick
	var out: PackedInt64Array = _native.apply(reader._bytes, args, interpolator._native)
	if out.size() < 2 or out[1] >= left:
		return left
	reader._bit_pos = out[0]
	var predicted := out[2] if out.size() > 2 else 0
	predicted_waiting = predicted > 0
	# A predicted entity gives the interpolator no sample.
	if left - out[1] > predicted:
		interpolator._note_timeline(tick)
	return out[1]


## Tells the library of a config change at run time (a cvar).
func _match_config(config: GSNetConfig) -> void:
	if _always_rows and config.skip_unchanged_state_applied != _skip:
		_skip = not _skip
		_native.set_skip_unchanged_hooks(_skip)
	if _mirrors and config.state_mirrors != _mirrors_on:
		_mirrors_on = not _mirrors_on
		_native.set_state_mirrors(_mirrors_on)
	if _predicts and config.reconcile_once_per_frame != _predicts_on:
		_predicts_on = not _predicts_on
		_native.set_apply_predicted(_predicts_on)


## Applies the unchanged list at [param reader] (the tail of a snapshot part) at [param tick] to every entity held here, the reader left after the list: [method GSNetManager._apply_unchanged_tail] in one call.
## Returns [code][bit position, ids listed, predicted entities waiting, n, n ids not held, then ids with no earlier sample to repeat][/code], the last two for the script to apply. Empty, the reader untouched: a list the script must read itself (a bad one, an older library, [member GSNetConfig.batch_unchanged] off, or an interpolator that keeps GDScript tracks).
func apply_tail(interpolator: GSNetInterpolator, reader: GSNetReader, tick: int, mark: int, max_listed: int) -> PackedInt64Array:
	predicted_waiting = false
	if not _predicts or not interpolator._native_only or not interpolator.config.batch_unchanged:
		return PackedInt64Array()
	_match_config(interpolator.config)
	var args := _tail_args
	args[0] = reader._bit_pos
	args[1] = reader._end_bits
	args[2] = GSNetRegistry.ID_BITS
	args[3] = tick
	args[4] = mark
	args[5] = max_listed
	var out: PackedInt64Array = _native.apply_tail(reader._bytes, args, interpolator._native)
	if out.size() < 4:
		return PackedInt64Array()
	reader._bit_pos = out[0]
	predicted_waiting = out[2] > 0
	# Listed, less the predicted, the ones not held and the ones without a sample: those repeated.
	if out[1] - out[2] - (out.size() - 4) > 0:
		interpolator._note_timeline(tick)
	return out


## The predicted entities applied since the last call: [code][net id, the server's values by property, ...][/code], for [method GSNetManager._queue_reconcile].
func take_predicted() -> Array:
	predicted_waiting = false
	return _native.take_predicted()


## Offers [param identity], just applied by the script, to the batch: held from the next snapshot on if all of it is the batch's to do.
func hold(interpolator: GSNetInterpolator, identity: GSNetIdentity) -> void:
	var net_id := identity.net_id
	if _never.has(net_id) or _native.has(net_id):
		return
	var predicted := identity.predicted
	if predicted:
		if not _predicts or not interpolator.config.reconcile_once_per_frame:
			return
	elif not interpolator.has_track(net_id):
		return
	# Null when the library holds the only tracks (GSNetInterpolator._native_only).
	var track: Object = interpolator._tracks.get(net_id)

	var parts: Array = []
	for behaviour in identity.behaviours:
		if not behaviour.is_bound():
			return
		var codec: Object = behaviour._sim_codec
		var names: Array = []
		var flags := PackedByteArray()
		for i in range(behaviour.net_vars.size()):
			var declaration := behaviour.net_vars[i]
			if codec == null or not codec.is_native(i) or declaration.change_handler.is_valid():
				_never[net_id] = true
				return
			names.append(declaration.property)
			flags.append(1 if declaration.interpolate else 0)
		# A predicted one's values are read back too, to put the prediction in place again.
		if not behaviour.batch_writes or (predicted and not (behaviour._native_direct_reads() and behaviour._native_direct_writes())):
			_never[net_id] = true
			return
		# Hooked only when the script overrides the inherited no-op ([method GSNetBehaviour.listens_state_applied]).
		var row := [behaviour, codec, names, flags, behaviour.listens_state_applied()]
		if predicted:
			row.append(behaviour.state_applied_every_snapshot)
			row.append(behaviour.state_groups)
			row.append(_rules(behaviour))
		elif _always_rows:
			row.append(behaviour.state_applied_every_snapshot)
			if _group_rows and not behaviour.state_groups.is_empty():
				row.append(behaviour.state_groups)
		# A library that cannot group leaves the mask at "all changed": the hook does all its work.
		behaviour._changed_groups = -1
		parts.append(row)

	var held: bool = _native.register_predicted(net_id, parts) if predicted else _native.register(net_id, parts, track)
	if not held:
		_never[net_id] = true
		return
	# A new owner may make it predicted, or no longer: the script takes it from there.
	var changed := _on_owner_changed.bind(net_id)
	if not identity.owner_changed.is_connected(changed):
		identity.owner_changed.connect(changed)


## Per declaration of [param behaviour], what a rewind asks of it: 1 where the client predicts the value, plus 2 where it is sent at a rate of its own.
func _rules(behaviour: GSNetBehaviour) -> PackedByteArray:
	var rules := PackedByteArray()
	for declaration in behaviour.net_vars:
		rules.append((1 if declaration.client_predicts else 0) + (2 if declaration.max_rate > 0.0 else 0))
	return rules


## The net ids of remote entities the last [method apply] changed a value of, in wire order (empty with a library older than API 26).
func last_changed() -> PackedInt64Array:
	return _native.last_changed() if _always_rows else PackedInt64Array()


## How many [code]_net_state_applied[/code] calls [member GSNetConfig.skip_unchanged_state_applied] saved in this batch.
func hooks_skipped() -> int:
	return _native.hooks_skipped() if _always_rows else 0


## Has the library do [param behaviour]'s [code]_net_state_applied[/code] on a snapshot that changed only its movement (API 35), for a carrier with [code]GSFpsNetSync[/code]'s properties and [param timer_scale]: the packed state into [param state] (a [code]GSFpsState[/code]), [param node] placed, the tick into [param tick_prop].
## [param guards] are [code][object, property, wanted bool][/code] rows; where one does not hold, or anything else changed, the script hook runs. Lasts until the entity is forgotten or held again.
## False: not held, not laid out so, or an older library.
func bind_state_mirror(behaviour: GSNetBehaviour, state: Object, node: Node3D, tick_prop: StringName, guards: Array, timer_scale: float) -> bool:
	if not _mirrors or behaviour.identity == null:
		return false
	return _native.bind_state_mirror(behaviour.identity.net_id, behaviour, state, node, tick_prop, guards, timer_scale)


## After [method bind_state_mirror]: declarations [param behaviour]'s [code]_net_state_applied[/code] only copies into another object (API 40), so a snapshot changing them needs no hook call either.
## [param rows] are [code][property, object, target property, offset, as float][/code]: a whole number takes the offset, and is set as a float if asked. All are set, in order, when any changed.
## False, changing nothing: no mirror bound, a property not declared, the second call for one mirror, or an older library.
func bind_state_copies(behaviour: GSNetBehaviour, rows: Array) -> bool:
	if not _mirrors or behaviour.identity == null or not _native.has_method(&"bind_state_copies"):
		return false
	return _native.call(&"bind_state_copies", behaviour.identity.net_id, behaviour, rows)


## How many hooks the state mirrors did the work of in this batch.
func hooks_mirrored() -> int:
	return _native.hooks_mirrored() if _mirrors else 0


func has(net_id: int) -> bool:
	return _native.has(net_id)


func size() -> int:
	return _native.size()


func forget(net_id: int) -> void:
	_native.forget(net_id)
	_never.erase(net_id)


func clear() -> void:
	_native.clear()
	_never.clear()


func _on_owner_changed(_old: int, _new: int, net_id: int) -> void:
	forget(net_id)

