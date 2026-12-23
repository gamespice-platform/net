class_name GSNetTeleportCut
extends RefCounted
## Finds a teleport (a respawn) in the snapshot stream, for [GSNetInterpolator.push]: a jump past [member GSNetConfig.teleport_distance]
## since the entity's previous sample is drawn at the new place from the tick before it, not glided to across the gap.
## gs-sim cuts by itself ([code]set_teleport_cut[/code], API 45), snapshot batches included; an older library's batch pushes past this and does not cut.
## [method held] returns the previous values to push at [code]tick - 1[/code], so either sampler sees a one-tick blend.

## Per entity: [tick, position] of the last sample seen.
var _last_pos: Dictionary = {}
## Per entity: the values of the last sample seen.
var _last_values: Dictionary = {}
## Jumps cut so far.
var count: int = 0


## The values to hold at [code]tick - 1[/code] when [param values] at [param tick] is a teleport for [param net_id]; an empty dictionary when it is not.
func held(config: GSNetConfig, net_id: int, tick: int, values: Dictionary) -> Dictionary:
	var at: Variant = values.get(config.teleport_property)
	if not at is Vector3:
		return {}
	var before: Variant = _last_pos.get(net_id)
	var previous: Dictionary = _last_values.get(net_id, values)
	_last_pos[net_id] = [tick, at]
	_last_values[net_id] = values
	if before == null:
		return {}
	var from_tick: int = before[0]
	if tick - from_tick > 1 and tick > from_tick and (before[1] as Vector3).distance_to(at) > config.teleport_distance:
		count += 1
		return previous.duplicate()
	return {}


## [method held] for an entity whose samples are kept in [param track] (null before its first): the newest one is the previous sample, whoever pushed it.
static func held_from(config: GSNetConfig, track: GSNetInterpTrack, tick: int, values: Dictionary) -> Dictionary:
	var at: Variant = values.get(config.teleport_property)
	if track == null or track.is_empty() or not at is Vector3 or tick - track.newest_tick() <= 1:
		return {}
	var previous: Dictionary = track.samples[track.samples.size() - 1]["values"]
	var before: Variant = previous.get(config.teleport_property)
	if before is Vector3 and (before as Vector3).distance_to(at) > config.teleport_distance:
		return previous.duplicate()
	return {}


func forget(net_id: int) -> void:
	_last_pos.erase(net_id)
	_last_values.erase(net_id)


func clear() -> void:
	_last_pos.clear()
	_last_values.clear()
