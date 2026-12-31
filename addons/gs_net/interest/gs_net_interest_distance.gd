@tool
class_name GSNetInterestDistance
extends GSNetInterest

## Replicates entities within a radius of the observer. The simplest useful strategy, and enough for
## most games.

## Default radius in metres.
@export var radius: float = 200.0

## Per-tag overrides, as [code]tag -> radius[/code].
@export var radius_by_tag: Dictionary = {}

## Entities with any of these tags are always replicated. For categories rather than individuals —
## [member GSNetIdentity.always_relevant] covers a single entity, this covers "every objective".
@export var always_tags: PackedStringArray = PackedStringArray()

## Use squared distance and skip the square root. Free correctness-preserving speedup; off only if a
## subclass overrides the comparison in a way that needs real distances.
@export var use_squared: bool = true

## The map's potentially visible set: an in-range entity is dropped when nothing in the observer's cluster could see its cluster; null is
## distance only. Owned, always-relevant and [member always_tags] entities are never dropped. Cuts what a wall hides (on an indoor map smaller
## than [member radius] the only cut); [method invalidate]s on change.
@export var visibility: GSNetVisibility = null:
	set(value):
		visibility = value
		invalidate()

## The switch for [member visibility] without unloading it (a cvar, a mode with x-ray).
@export var visibility_enabled: bool = true:
	set(value):
		if value != visibility_enabled:
			visibility_enabled = value
			invalidate()

## Within this many metres [member visibility] is not asked: what is close behind a wall is heard,
## and is round the corner a moment later. 0 asks at every distance.
@export var visibility_audible_radius: float = 8.0

## Per identity (by instance id), its cluster this snapshot ([method _prepare]); empty outside a snapshot. Not keyed by the
## node: a typed Object key validates with get_script(), which a Node in the tree refuses off the main thread, so every
## worker-thread lookup would fail.
var _clusters: Dictionary[int, int] = {}


func _init() -> void:
	strategy_name = "distance"


func describe() -> Dictionary:
	var d := super.describe()
	d["radius"] = radius
	d["tag_radii"] = radius_by_tag
	d["visibility"] = visibility.describe() if _visibility_on() else "off"
	return d


