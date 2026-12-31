class_name GSNetInputWire
extends GSSimNetInputLayout
## How the commands of one script are read when it declares its layout ([method GSNetInput._wire_layout]): the layout kept once per script,
## and GameSpice Sim's [code]GSSimInputRead[/code], which reads a packet's commands and sets their fields in one call. For a
## script that overrides [code]_read[/code] below the one declaring the layout, the script reads. docs/native.md.
## [code]GSSimInputWire[/code] writes the declared fields unless the command has its own codec.

const CLASS := &"GSSimInputRead"
const WRITER_CLASS := &"GSSimInputWire"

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
	return wire


# Untyped calls: naming GSNetInput here would have the two scripts hold each other.
func _init(input: RefCounted, script: Script) -> void:
	_prepare_layout(input, script)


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
