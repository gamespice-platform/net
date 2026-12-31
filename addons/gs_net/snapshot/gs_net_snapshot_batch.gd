class_name GSNetSnapshotBatch
extends GSSimNetSnapshotBatchHost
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
