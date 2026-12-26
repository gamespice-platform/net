class_name GSNetInputWire
extends RefCounted
## How the commands of one script are read when it declares its layout ([method GSNetInput._wire_layout]): the layout kept once per script,
## and GameSpice Sim's [code]GSSimInputRead[/code], which reads a packet's commands and sets their fields in one call. Without the library, with
## [member native] false, or for a script that overrides [code]_read[/code] below the one declaring the layout, the script reads. docs/native.md.
## [code]GSSimInputWire[/code] writes them the same way, once its bits are proven to be those of the script's own [code]_write[/code].

const CLASS := &"GSSimInputRead"
const WRITER_CLASS := &"GSSimInputWire"

## False: every command is read in script. For tests and measurements.
static var native := true
static var _found: Dictionary[Script, GSNetInputWire] = {}

var layout: PackedFloat64Array
## One property per row: [code]move[/code], [code]move:yaw[/code] for a member's, empty for a row only read. Empty when no layout is declared.
var names: PackedStringArray
var _paths: Array[NodePath] = []
var _reader: Object = null
var _writer: Object = null
## False too when the script overrides [code]_write[/code] below the layout: its own runs.
var _may_write := false
## The command's own properties the layout sets, or sets a member of.
var _heads: Array[StringName] = []
## False when the script overrides [code]_read[/code] below the layout, which then says nothing about it.
var _describes := false


## The wire of [param input]'s script.
static func of(input: RefCounted) -> GSNetInputWire:
	var script: Script = input.get_script()
	var wire: GSNetInputWire = _found.get(script)
	if wire == null:
		wire = GSNetInputWire.new(input, script)  # perf-lint: allow alloc once per script, then cached
		_found[script] = wire
		if wire._describes and OS.is_debug_build():
			wire._prove(script)
		wire._find_writer(input, script)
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
		var head := StringName(property.get_slice(":", 0))
		if not property.is_empty() and not _heads.has(head):
			_heads.append(head)
	var owner := script
	while owner.get_base_script() != null and GSNativeHooks.overrides(owner, owner.get_base_script(), ["_wire_layout"]).is_empty():
		owner = owner.get_base_script()
	_describes = not GSNativeHooks.overridden(input, owner, ["read", "_read"], "input read")
	_may_write = _describes and not GSNativeHooks.overridden(input, owner, ["write", "_write"], "input write")
	if not _describes or not ClassDB.class_exists(CLASS):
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


## Whether the commands are written natively too.
func writes() -> bool:
	return native and _writer != null


## Whether the layout says what the script reads: [method GSNetInput.round_trip] then reads into a new command, as the server does.
func describes() -> bool:
	return _describes


## [method GSNetInput.round_trip] natively, through [param fresh], a new command. False, with nothing changed, when the script has to.
func round_trip(input: RefCounted, fresh: RefCounted) -> bool:
	return writes() and _writer.call(&"round_trip", input, fresh)  # perf-lint: allow dynamic_call as read_batch


## What [param input] writes, read into [param fresh]. False, with nothing changed, when the script has to.
func copy(input: RefCounted, fresh: RefCounted) -> bool:
	return writes() and _writer.call(&"copy", input, fresh)  # perf-lint: allow dynamic_call as read_batch


## Gives [param input] what [param fresh] holds of the layout, its tick and its delta. The members it held are the caller's and stay as they were.
func adopt(input: RefCounted, fresh: RefCounted) -> void:
	input.set(&"tick", fresh.get(&"tick"))  # perf-lint: allow dynamic_call without the library only
	input.set(&"delta", fresh.get(&"delta"))  # perf-lint: allow dynamic_call without the library only
	for head in _heads:
		input.set(head, fresh.get(head))  # perf-lint: allow dynamic_call without the library only


## [method GSNetInput.write_batch] natively, at most [param most] commands. False, with nothing written, when the script has to.
func write_batch(to: GSNetWriter, inputs: Array, most: int) -> bool:  # perf-lint: allow untyped_array the caller's
	if not writes():
		return false
	var run: Array = _writer.call(&"write_batch", inputs, most)  # perf-lint: allow all the library's call and its result
	if run.is_empty():
		return false
	to.write_shifted_run(run[0], run[1])
	return true


## The native writer, kept only when it writes this script's commands to the bit as the script does: a [code]_write[/code] may clamp or skip what
## a layout cannot say, so it is compared once per script, in every build. A command with [code]native_row()[/code] and
## [code]native_targets()[/code] is written from those.
func _find_writer(input: RefCounted, script: Script) -> void:
	if _reader == null or not _may_write or not ClassDB.class_exists(WRITER_CLASS):
		return
	var by_row := input.has_method(&"native_row") and input.has_method(&"native_targets")  # perf-lint: allow dynamic_call once per script, then cached
	var writer: Object = ClassDB.instantiate(WRITER_CLASS)  # perf-lint: allow dynamic_call once per script, then cached
	if not writer.call(&"configure", layout, names, script, by_row):  # perf-lint: allow dynamic_call once per script, then cached
		return
	var random := RandomNumberGenerator.new()  # perf-lint: allow all once per script, then cached
	random.seed = 2
	for sample in 17:
		var command := input
		if sample > 0:
			var bytes := PackedByteArray()  # perf-lint: allow all once per script, then cached
			bytes.resize(96)
			for i in bytes.size():
				bytes[i] = random.randi() & 0xff
			command = script.new()  # perf-lint: allow all once per script, then cached
			read_one(bytes, command)
		var by_hand := GSNetWriter.new(32)  # perf-lint: allow all once per script, then cached
		command.call(&"write", by_hand)  # perf-lint: allow all once per script, then cached
		if writer.call(&"write_one", command) != by_hand.to_bytes():  # perf-lint: allow dynamic_call once per script, then cached
			return
	_writer = writer


## The layout's fields read in script and set on [param input]. Rows a clear flag passes over keep the value they have.
func read_fields(from: GSNetReader, input: RefCounted) -> void:
	var fields := from.read_fields(layout, names)
	for row in names.size():
		if fields.has(names[row]):
			input.set_indexed(_paths[row], fields[names[row]])


## Debug builds, once per script: a layout that reads random bits otherwise than the script's own [code]_read[/code] is an error, and the script reads.
func _prove(script: Script) -> void:
	var wrong := _differences(script, PackedByteArray())
	if not wrong.is_empty():
		push_error("GSNetInput: the _wire_layout() of %s reads otherwise than its _read(): %s. The script reads." % [script.resource_path, wrong])  # perf-lint: allow all once per script in debug builds, and in tests
		_reader = null


## What a layout reads otherwise than the script's own [code]_read[/code] does, over [param input] as written and over random bits: property
## names, "length" when they stop at different bits, "native" before one gs-sim reads otherwise. Empty when all agree: a game's test of its layout.
static func differences(input: RefCounted) -> PackedStringArray:
	var wire := of(input)
	if wire.names.is_empty():
		return PackedStringArray(["no layout"])  # perf-lint: allow all once per script in debug builds, and in tests
	var writer := GSNetWriter.new(32)  # perf-lint: allow all once per script in debug builds, and in tests
	input.call(&"write", writer)  # perf-lint: allow all once per script in debug builds, and in tests
	return wire._differences(input.get_script(), writer.to_bytes())


func _differences(script: Script, written: PackedByteArray) -> PackedStringArray:
	var found: Dictionary[String, bool] = {}  # perf-lint: allow all once per script in debug builds, and in tests
	if not written.is_empty():
		_compare(script, written, found)
	var random := RandomNumberGenerator.new()  # perf-lint: allow all once per script in debug builds, and in tests
	random.seed = 1
	for sample in 32:
		var bytes := PackedByteArray()  # perf-lint: allow all once per script in debug builds, and in tests
		bytes.resize(96)
		for i in bytes.size():
			bytes[i] = random.randi() & 0xff
		_compare(script, bytes, found)
	return PackedStringArray(found.keys())  # perf-lint: allow all once per script in debug builds, and in tests


func _compare(script: Script, bytes: PackedByteArray, found: Dictionary[String, bool]) -> void:
	var by_hand: RefCounted = script.new()  # perf-lint: allow all once per script in debug builds, and in tests
	var from := GSNetReader.new(bytes)  # perf-lint: allow all once per script in debug builds, and in tests
	by_hand.call(&"read", from)  # perf-lint: allow all once per script in debug builds, and in tests
	var by_rows: RefCounted = script.new()  # perf-lint: allow all once per script in debug builds, and in tests
	var rows := GSNetReader.new(bytes)  # perf-lint: allow all once per script in debug builds, and in tests
	by_rows.set(&"tick", rows.read_uint(32))  # perf-lint: allow all once per script in debug builds, and in tests
	by_rows.set(&"delta", rows.read_float_range(0.0, 0.5, 12))  # perf-lint: allow all once per script in debug builds, and in tests
	read_fields(rows, by_rows)
	if rows.exhausted != from.exhausted or (not from.exhausted and rows.bit_position() != from.bit_position()):
		found["length"] = true
	if rows.exhausted or from.exhausted:
		return
	var by_library: RefCounted = script.new() if _reader != null else null
	if by_library != null:
		read_one(bytes, by_library)
	for row in names.size():
		if names[row].is_empty():
			continue
		# As bytes: NaN is not equal to itself.
		var value := var_to_bytes(by_hand.get_indexed(_paths[row]))
		if var_to_bytes(by_rows.get_indexed(_paths[row])) != value:
			found[names[row]] = true
		if by_library != null and var_to_bytes(by_library.get_indexed(_paths[row])) != value:
			found["native " + names[row]] = true  # perf-lint: allow all once per script in debug builds, and in tests
