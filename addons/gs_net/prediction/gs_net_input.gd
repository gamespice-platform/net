@tool
class_name GSNetInput
extends GSSimNetInput

## One tick's input from one player. Subclass it for your game's controls. [b]Inputs, not state.[/b] A
## client sends what the player did — "move forward, look here, fire" — never where it ended up.

## gs-sim's reader and writer of a packet's commands.
static var _batch: Object = ClassDB.instantiate(&"GSSimNetInputs") if ClassDB.class_exists(&"GSSimNetInputs") else null

func _write(writer: GSNetWriter) -> void:
	write_body(writer)


## Reads what [method _write] wrote. The default reads by [method _wire_layout].
func _read(reader: GSNetReader) -> void:
	read_body(reader)


## What [method _write] writes, as [method GSNetReader.read_fields] rows, with a property per row in [method _wire_names]
## ([code]move:yaw[/code] for a member's). Declared, GameSpice Sim reads a packet's commands in one call. Constants of the script:
## asked once. A [code]_read[/code] kept beside it must read the same; one overridden further down wins over it.
## The library also writes by it where that gives the bits of [method _write]; a [code]FLAG[/code] row without a name is then
## set when the first named row behind it holds zero or more. docs/native.md.
func _wire_layout() -> PackedFloat64Array:
	return PackedFloat64Array()


func _wire_names() -> PackedStringArray:
	return PackedStringArray()


## Clamps fields into legal ranges. Called on the server after decoding. Override for anything a client
## could exaggerate.
func _sanitise() -> void:
	pass


## Whether two inputs are identical, for redundancy suppression. Override when your input has fields
## worth comparing.
func _equals(_other: GSNetInput) -> bool:
	return false


## Clears what this input would make happen, keeps where it looks: given to a silent player.
## The default calls [code]neutralise()[/code] on each member that has one; override for plain
## fields, calling [code]super()[/code] first.
func _neutralise() -> void:
	neutral_body()


## A copy of this input with [method _neutralise] applied, for [param p_tick].
func neutralised(p_tick: int) -> GSNetInput:
	return neutral_copy(p_tick) as GSNetInput


func equals(other: GSNetInput) -> bool:
	if other == null:
		return false
	return _equals(other)


func _to_string() -> String:
	return "GSNetInput(tick %d)" % tick


## Most inputs one batch carries. Four bits of count.
const BATCH_MAX := 15


## Writes [param inputs] (oldest first, ticks ascending) as one batch: a count, the first tick in full
## and each later one as the step from the one before, then each input's delta and fields.
# native-twin: GSSimNetInputs.write
static func write_batch(writer: GSNetWriter, inputs: Array) -> void:
	_batch.write(writer, inputs)


## Reads what [method write_batch] wrote, building each input with [param make] (a [Callable] returning
## a new instance of the game's subclass). Oldest first. Untrusted: the count is four bits, a tick step
## is at least one, and a batch that runs out part-way, or steps past 32 bits, returns what was read whole before it.
# native-twin: GSSimNetInputs.fill
static func read_batch(reader: GSNetReader, make: Callable) -> Array[GSNetInput]:
	var out: Array[GSNetInput] = []
	_batch.fill(out, reader, make)
	return out


## A client's queue of inputs, on both sides of the connection. On the client it is the replay history
## for reconciliation.
class Buffer extends GSSimNetInputBuffer:
	## Inputs held, oldest first.
	var _inputs: Array[GSNetInput] = []

	## Most inputs kept.
	var capacity: int = 120

	## Last tick handed to the simulation.
	var _last_consumed_tick: int = -1

	## Inputs the server had to invent because none arrived.
	var starved_count: int = 0

	## Inputs discarded for arriving after their tick had passed.
	var late_count: int = 0

	## Inputs discarded for duplicating one already held.
	var duplicate_count: int = 0

	## Inputs dropped past [member capacity] before the simulation took them, counted by gs-sim (API 388).
	var overflow_count: int = 0

	## Server side: the newest input tick ever offered to [method push], late ones included.
	var _newest_tick: int = -1

	## Server side: the least [i]arrival lead[/i] seen since [method take_lead_sample] last took it, and
	## the input tick it was measured on.
	var _lead_min: int = LEAD_NONE
	var _lead_input_tick: int = -1

	## No arrival measured since the last sample was taken.
	const LEAD_NONE := 1 << 30

	## Client side: the newest input [method acknowledge] dropped. The server ran a hole right
	## after it on this command, so a replay starting inside the hole needs it still.
	var _acknowledged: GSNetInput = null

	## gs-sim's predictor, told of every change to the inputs while it replays from them ([GSNetPredictor]); null otherwise.
	var mirror: Object = null

	var _input_result: Script = GSResult

	func _init(p_capacity: int = 120) -> void:
		capacity = p_capacity

	func describe() -> Dictionary:
		return {
			"queued": _inputs.size(),
			"last_consumed": _last_consumed_tick,
			"starved": starved_count,
			"late": late_count,
			"overflow": overflow_count,
			"duplicates": duplicate_count,
		}
