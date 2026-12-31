class_name GSNetSnapshot
extends GSSimNetSnapshot

## One tick's worth of world state. Used in three places, which is why it is a value object rather than
## a message: the server keeps recent ones as delta baselines, the client buffers them for
## interpolation, and lag compensation searches them to rewind.

## Tick this state belongs to.
var tick: int = 0

## Local time it was created or received, in milliseconds. Interpolation works in wall time rather than
## tick numbers, because a client's tick estimate drifts and the arrival spacing is what actually needs
## smoothing.
var received_at_ms: int = 0

## net_id -> {property: value}
var entities: Dictionary = {}

## Ids that despawned as of this tick.
var despawned: PackedInt64Array = PackedInt64Array()

## Ids that spawned as of this tick, with their prefab and owner.
var spawned: Array[Dictionary] = []

## Tick this snapshot was encoded against, or 0 for a full state.
var baseline_tick: int = 0


func _init(p_tick: int = 0) -> void:
	tick = p_tick
	received_at_ms = Time.get_ticks_msec()


func describe() -> Dictionary:
	return {
		"tick": tick,
		"entities": entities.size(),
		"spawned": spawned.size(),
		"despawned": despawned.size(),
		"baseline": baseline_tick,
		"full": is_full_state(),
	}


func _to_string() -> String:
	return "GSNetSnapshot(tick %d, %d entities%s)" % [
		tick, entities.size(), "" if is_full_state() else ", delta"
	]
