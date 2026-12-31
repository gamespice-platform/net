@tool
class_name GSNetInterestGrid
extends GSNetInterest

## Spatial-hash interest, for worlds with too many entities to scan per observer.
## [GSNetInterestDistance] is O(observers × entities).

## Cell edge length in metres.
@export var cell_size: float = 128.0

## Radius in metres.
@export var radius: float = 200.0

## Entities with any of these tags are always replicated.
@export var always_tags: PackedStringArray = PackedStringArray()

## Bin on the horizontal plane only. Right for almost every game: worlds are much wider than they are
## tall, and a third axis multiplies the cell count for a dimension that rarely separates anything.
@export var ignore_vertical: bool = true

## cell key -> Array[GSNetIdentity]
var _cells: Dictionary[int, Array] = {}
var _indexed_count: int = 0

## Selects the packed native index or the dictionary-backed index.
@export var native: bool = true

var _index: RefCounted = null
var _slots: Array[GSNetIdentity] = []


func _init() -> void:
	strategy_name = "grid"


## Rebuilds the index.
func _prepare(all: Array[GSNetIdentity], _context: Dictionary) -> void:
	GSSimNetTables.prepare_grid(self, all)


## Returns only entities in the cells the observer's radius touches.
func _candidates(observer: GSNetIdentity, all: Array[GSNetIdentity], _context: Dictionary) -> Variant:
	return GSSimNetTables.grid_candidates(self, observer, all)


func _is_relevant(
	observer: GSNetIdentity,
	entity: GSNetIdentity,
	_context: Dictionary
) -> bool:
	if observer == null:
		return true

	for tag in always_tags:
		if entity.has_tag(tag):
			return true

	# The cell query is a coarse filter — a cell that overlaps the radius contains
	# entities outside it — so the exact check still runs, on a much smaller set.
	return observer.world_position().distance_squared_to(
		entity.world_position()
	) <= radius * radius


func _score(
	observer: GSNetIdentity,
	entity: GSNetIdentity,
	_context: Dictionary
) -> float:
	if observer == null:
		return entity.priority

	var distance := observer.world_position().distance_to(entity.world_position())
	return entity.priority * (1.0 - clampf(distance / maxf(1.0, radius), 0.0, 1.0))


func describe() -> Dictionary:
	var d := super.describe()
	d["cell_size"] = cell_size
	d["radius"] = radius
	d["cells"] = _cells.size() if _index == null else int(_index.call(&"cell_count"))
	d["native"] = _index != null
	d["indexed"] = _indexed_count
	return d


## Thread-safe as itself, not as a subclass: see [method GSNetInterest.is_thread_safe].
## Reads only frozen positions, the identities' fields, its own exports and the index ([member _cells], or the native one: its `query` changes
## nothing, so workers share it), built on the main thread by [method _prepare].
func is_thread_safe() -> bool:
	return (get_script() as Script).get_global_name() == &"GSNetInterestGrid"
