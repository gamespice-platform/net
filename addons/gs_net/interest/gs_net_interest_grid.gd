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


func describe() -> Dictionary:
	var d := super.describe()
	d["cell_size"] = cell_size
	d["radius"] = radius
	d["cells"] = _cells.size() if _index == null else int(_index.call(&"cell_count"))
	d["native"] = _index != null
	d["indexed"] = _indexed_count
	return d


