class_name GSNetSnapshotBatch
extends RefCounted
## GameSpice Sim's native snapshot batch ([code]GSSimSnapshotBatch[/code]): a client's whole-snapshot decode and push in one call, for remote entities whose per-entity work is data only. It does what GSSimNetReceive does for a remote one: decodes each behaviour's state into its properties and [code]_baseline[/code], calls [code]_net_state_applied[/code] (only where a value changed, with [member GSNetConfig.skip_unchanged_state_applied]), and pushes the interpolated values to [code]GSSimInterpolator[/code].
## A predicted entity is held too with [member GSNetConfig.reconcile_once_per_frame] (API 44): its state is read under the prediction and the server's values wait in the library for the reconcile. A part's list of unchanged entities is applied the same way. gs-sim's [code]GSSimNetReceive[/code] drives both, and [method hold] is asked once per entity.
## An entity it does not hold (not seen yet, or with a change handler, a script-read declaration or [member GSNetBehaviour.batch_writes] off) and any body it cannot decode the script's way is left to the script, so errors, logs and counters stay the script's. Required, like the interpolator that makes it. docs/native.md.

const CLASS := &"GSSimSnapshotBatch"

var _native: Object
## net_id -> true: an entity that can never be held, not asked again until it is forgotten.
var _never := {}
## The [member GSNetConfig.skip_unchanged_state_applied] the library was last given, so a change at run time (a cvar) reaches it.
var _skip := false
## The [member GSNetConfig.state_mirrors] the library was last given.
var _mirrors_on := true
## Whether the library was last told to apply the predicted entities.
var _predicts_on := false
## Whether the last apply left predicted entities waiting (set by gs-sim).
var predicted_waiting := false


## A batch, or null without the library (the interpolator has said so already).
static func create(config: GSNetConfig) -> GSNetSnapshotBatch:
	if not ClassDB.class_exists(CLASS):
		return null
	var batch := GSNetSnapshotBatch.new()
	batch._native = ClassDB.instantiate(CLASS)
	if batch._native == null:
		return null
	batch._skip = config.skip_unchanged_state_applied
	batch._native.set_skip_unchanged_hooks(batch._skip)
	return batch


## Offers [param identity], just applied by the script, to the batch: held from the next snapshot on if all of it is the batch's to do.
func hold(interpolator: GSNetInterpolator, identity: GSNetIdentity) -> void:
	var net_id := identity.net_id
	if _never.has(net_id) or _native.has(net_id):
		return
	var predicted := identity.predicted
	if predicted:
		if not interpolator.config.reconcile_once_per_frame:
			return
	elif not interpolator.has_track(net_id):
		return

	var parts: Array = []
	for behaviour in identity.behaviours:
		if not behaviour.is_bound():
			return
		var codec: Object = behaviour._sim_codec
		var names: Array = []
		var flags := PackedByteArray()
		for i in range(behaviour.net_vars.size()):
			var declaration := behaviour.net_vars[i]
			if not codec.is_native(i) or declaration.change_handler.is_valid():
				_never[net_id] = true
				return
			names.append(declaration.property)
			flags.append(1 if declaration.interpolate else 0)
		# A predicted one's values are read back too, to put the prediction in place again.
		if not behaviour.batch_writes or (predicted and not (behaviour._native_direct_reads() and behaviour._native_direct_writes())):
			_never[net_id] = true
			return
		# Hooked only when the script overrides the inherited no-op ([method GSNetBehaviour.listens_state_applied]).
		var row := [behaviour, codec, names, flags, behaviour.listens_state_applied(), behaviour.state_applied_every_snapshot]
		if predicted:
			row.append(behaviour.state_groups)
			row.append(_rules(behaviour))
		elif not behaviour.state_groups.is_empty():
			row.append(behaviour.state_groups)
		# A library that cannot group leaves the mask at "all changed": the hook does all its work.
		behaviour._changed_groups = -1
		parts.append(row)

	var held: bool = _native.register_predicted(net_id, parts) if predicted else _native.register(net_id, parts, null)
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


## The net ids of remote entities the last apply changed a value of, in wire order.
func last_changed() -> PackedInt64Array:
	return _native.last_changed()


## How many [code]_net_state_applied[/code] calls [member GSNetConfig.skip_unchanged_state_applied] saved in this batch.
func hooks_skipped() -> int:
	return _native.hooks_skipped()


## Has the library do [param behaviour]'s [code]_net_state_applied[/code] on a snapshot that changed only its movement (API 35), for a carrier with [code]GSFpsNetSync[/code]'s properties and [param timer_scale]: the packed state into [param state] (a [code]GSFpsState[/code]), [param node] placed, the tick into [param tick_prop].
## [param guards] are [code][object, property, wanted bool][/code] rows; where one does not hold, or anything else changed, the script hook runs. Lasts until the entity is forgotten or held again.
## False: not held, not laid out so.
func bind_state_mirror(behaviour: GSNetBehaviour, state: Object, node: Node3D, tick_prop: StringName, guards: Array, timer_scale: float) -> bool:
	if behaviour.identity == null:
		return false
	return _native.bind_state_mirror(behaviour.identity.net_id, behaviour, state, node, tick_prop, guards, timer_scale)


## After [method bind_state_mirror]: declarations [param behaviour]'s [code]_net_state_applied[/code] only copies into another object (API 40), so a snapshot changing them needs no hook call either.
## [param rows] are [code][property, object, target property, offset, as float][/code]: a whole number takes the offset, and is set as a float if asked. All are set, in order, when any changed.
## False, changing nothing: no mirror bound, a property not declared, the second call for one mirror.
func bind_state_copies(behaviour: GSNetBehaviour, rows: Array) -> bool:
	if behaviour.identity == null:
		return false
	return _native.call(&"bind_state_copies", behaviour.identity.net_id, behaviour, rows)


## How many hooks the state mirrors did the work of in this batch.
func hooks_mirrored() -> int:
	return _native.hooks_mirrored()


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

