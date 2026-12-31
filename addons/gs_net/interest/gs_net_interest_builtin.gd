@tool
class_name GSNetInterestAll
extends GSNetInterest

## Replicates everything to everyone. The right choice more often than it looks: a co-op game with
## eight players and thirty entities has nothing to gain from filtering, and interest management that
## does no filtering still costs a query per observer per snapshot.

func _init() -> void:
	strategy_name = "all"
	# Nothing to cache — the answer is always the same, and re-deriving it is free.
	evaluation_interval_sec = 0.0


func native_interest_ok() -> bool:
	return is_thread_safe() and native_core is GSSimNetCore


func native_config(config: GSNetConfig) -> Dictionary:
	return {
		"on": true, "all": true, "distance_falloff": distance_falloff,
		"interval": evaluation_interval_sec, "far_every": far_every, "far_distance": far_distance,
		"far_by_tag": far_distance_by_tag, "far_coherent": far_coherent, "far_tiers": far_tiers,
		"aim_cone_deg": aim_cone_deg, "ticks_per_snapshot": config.ticks_per_snapshot(),
		"cap": config.entity_cap(), "send_budget": config.peer_send_budget, "invalidation": invalidation_serial,
	}


func _is_relevant(
	_observer: GSNetIdentity,
	_entity: GSNetIdentity,
	_context: Dictionary
) -> bool:
	return true


## Thread-safe as itself, not as a subclass: see [method GSNetInterest.is_thread_safe].
## Reads only frozen positions, the identities' fields and its own exports.
func is_thread_safe() -> bool:
	return (get_script() as Script).get_global_name() == &"GSNetInterestAll"
