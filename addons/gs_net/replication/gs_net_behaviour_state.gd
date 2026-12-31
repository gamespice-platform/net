@tool
extends GSSimNetBehaviourNode

## The per-peer view and encode-cache records of [GSNetBehaviour], in a base file of their own.
## Nothing here is used on its own.

var _state_result: Script = GSResult

const CHANNEL := "net.behaviour"

## The identity this belongs to. Set when the identity collects behaviours.
var identity: Node = null

## True only while [GSNetPredictor] replays an unacknowledged tick through [method _net_simulate] after a rewind; false for
## a tick's first prediction. A game that draws from its simulation (a muzzle flash, a re-equip) skips drawing on a replay.
## Comparing ticks cannot tell them apart after the clock snaps backwards, so the predictor sets this.
var net_replaying: bool = false

## GameSpice Sim's [code]GSSimNetPlayerWork[/code] for this behaviour, or null. While set, the server tick and the predictor
## run it instead of calling [method _net_apply_input] and [method _net_simulate]. Set it with [method GSNetBehaviour.use_net_work].
var net_work: Object = null

## Declared properties, in registration order.
var net_vars: Array[GSNetVar] = []

## property -> last value received, on a receiving peer. The receive side only; the send side is
## the snapshot core, one record per peer.
var _baseline: Dictionary = {}

## property -> true, for what the most recent [method read_state] carried. The receive side
## only; [method authoritative_values] needs to tell "sent now" from "sent earlier".
var _read_now: Dictionary = {}

var _registered: bool = false

## Whether a client's native snapshot batch ([GSNetSnapshotBatch]) may set this behaviour's properties itself. A behaviour that overrides [method _net_write_property] must turn this off (a script cannot be asked whether it overrides), or the batch skips the override.
var batch_writes := true

## Run [method _net_state_applied] on every snapshot this behaviour is in, even one that changed none of its values. Off: with [member GSNetConfig.skip_unchanged_state_applied]
## the hook runs only when a value changed (or on a predicted rewind). Turn it on for a hook that counts snapshots or keeps a timer of its own.
var state_applied_every_snapshot := false

## Optional group bit (0..62) per declaration index ([member net_vars] order); empty: no grouping. With groups, a read sets
## [member _changed_groups] to the mask of groups whose values changed, so a [method GSNetBehaviour._net_state_applied] can skip
## the work of groups that did not move. Set it before the behaviour is registered (the native batch reads it when it holds the entity).
var state_groups := PackedByteArray()

## The groups ([member state_groups]) whose values the last read changed, as a bit mask; -1: unknown or all (a rewind, or no
## groups). Valid inside [method GSNetBehaviour._net_state_applied].
var _changed_groups: int = -1

## GameSpice Sim's snapshot codec for this behaviour ([GSNetSimCodec]), made when its declarations are registered.
var _sim_codec: Object = null
var _config: GSNetConfig = null

## The tick of the snapshot [member _baseline] was last read from, on a receiving peer; -1
## before the first. What [method extrapolated_value] measures the age of what it heard by.
var _read_tick: int = -1


## Declare replicated properties here, with [method replicate].
func _register_net_vars() -> void:
	pass


## Called once this entity has a network id, on every peer: the place for setup that needs
## [member GSNetIdentity.is_owner] or authority, neither known in [method Node._ready].
func _net_ready() -> void:
	pass


## Called before the entity is removed from the network.
func _net_removed() -> void:
	pass


## Fixed-tick simulation. Runs only where this entity can be simulated ([method GSNetIdentity.can_simulate]).
## On a predicted entity it runs on the owning client and the server with the same inputs, so it must
## be deterministic: no wall clock, unseeded random, or other players' unpredicted state.
func _net_simulate(_tick: int, _delta: float) -> void:
	pass


## Whether simulating this behaviour on its owning client would change anything now, asked on a
## predicted entity after a reconcile rewound it. False when every behaviour says so (a dead player
## simulates nothing) and the rewind is kept without replaying the lead. Default true.
func _net_predicts() -> bool:
	return true


## Hands this behaviour the input for [param _tick], before [method _net_simulate]: on the server for
## the entities the sending peer owns, on the owning client when predicting and replaying. Default:
## ignored. A virtual rather than looked up by name, so the per-tick call is a direct one.
func _net_apply_input(_input: GSNetInput, _tick: int) -> void:
	pass


## Extra state [GSNetHistory] records beside position and rotation each tick (a crouch flag, an
## animation frame), merged across the entity's behaviours. Default: none, a shared read-only empty
## dictionary, so a behaviour that adds nothing allocates nothing.
func _net_record_history() -> Dictionary:
	return _NO_HISTORY


const _NO_HISTORY: Dictionary = {}


## Called on a receiving peer after a batch of properties is applied.
##
## For work that should happen once per update rather than once per property.
func _net_state_applied(_tick: int) -> void:
	pass


## Reads a property. Override to compute rather than store. Called every frame on a remote entity after
## [GSNetInterpolator] wrote the smoothed values, unlike [method _net_state_applied] (snapshot rate).
## It does not record the tick: it is a render tick, and recording it would make reconciliation rewind to one never sent.
func _net_interpolated(_tick: int) -> void:
	pass


func _net_read_property(property: StringName) -> Variant:
	return get(property)
