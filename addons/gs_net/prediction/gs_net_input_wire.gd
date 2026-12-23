class_name GSNetInputWire
extends RefCounted
## How the commands of one script are read when it declares its layout ([method GSNetInput._wire_layout]): the layout kept once per script,
## and GameSpice Sim's [code]GSSimInputRead[/code], which reads a packet's commands and sets their fields in one call. Without the library, with
## [member native] false, or for a script that overrides [code]_read[/code] below the one declaring the layout, the script reads. docs/native.md.

const CLASS := &"GSSimInputRead"

## False: every command is read in script. For tests and measurements.
static var native := true
static var _found: Dictionary[Script, GSNetInputWire] = {}

var layout: PackedFloat64Array
## One property per row: [code]move[/code], [code]move:yaw[/code] for a member's, empty for a row only read. Empty when no layout is declared.
var names: PackedStringArray
var _paths: Array[NodePath] = []
var _reader: Object = null


## The wire of [param input]'s script.
static func of(input: RefCounted) -> GSNetInputWire:
	var script: Script = input.get_script()
	var wire: GSNetInputWire = _found.get(script)
	if wire == null:
		wire = GSNetInputWire.new(input, script)  # perf-lint: allow alloc once per script, then cached
		_found[script] = wire
	return wire


# Untyped calls: naming GSNetInput here would have the two scripts hold each other.
func _init(input: RefCounted, script: Script) -> void:
	layout = input.call(&"_wire_layout")
	names = input.call(&"_wire_names")
	if layout.size() != names.size() * 4 or names.has("ok"):
		push_error("GSNetInput: _wire_names() needs one name per _wire_layout() row, none of them \"ok\".")
		names = PackedStringArray()
	if names.is_empty():
		return
	for property in names:
		_paths.append(NodePath(property))
	var owner := script
	while owner.get_base_script() != null and GSNativeHooks.overrides(owner, owner.get_base_script(), ["_wire_layout"]).is_empty():
		owner = owner.get_base_script()
	if GSNativeHooks.overridden(input, owner, ["read", "_read"], "input read") or not ClassDB.class_exists(CLASS):
		return
	_reader = ClassDB.instantiate(CLASS)
	if not _reader.call(&"configure", layout, names):
		_reader = null


func is_native() -> bool:
	return native and _reader != null


## [method GSNetInput.read_batch] past its count, natively: [param first] and what [param make] returns, each set as read.
func read_batch(from: GSNetReader, count: int, first: RefCounted, make: Callable) -> Array:  # perf-lint: allow untyped_array the library's
	# One call per packet in place of one per field; the class is absent on the web, so it cannot be typed.
	var read: Array = _reader.call(&"read_batch", from._bytes, from._bit_pos, from._end_bits, count, first, make)  # perf-lint: allow all the library's call and its result
	from._bit_pos = read[1]
	from.exhausted = read[2]
	return read[0]


## [method GSNetInput.read] of one whole command into [param input], natively.
func read_one(bytes: PackedByteArray, input: RefCounted) -> void:
	_reader.call(&"read_one", bytes, input)  # perf-lint: allow dynamic_call as read_batch


## The layout's fields read in script and set on [param input]. Rows a clear flag passes over keep the value they have.
func read_fields(from: GSNetReader, input: RefCounted) -> void:
	var fields := from.read_fields(layout, names)
	for row in names.size():
		if fields.has(names[row]):
			input.set_indexed(_paths[row], fields[names[row]])
