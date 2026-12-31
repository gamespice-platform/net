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


