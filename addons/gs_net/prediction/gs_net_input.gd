@tool
class_name GSNetInput
extends RefCounted

## One tick's input from one player. Subclass it for your game's controls. [b]Inputs, not state.[/b] A
## client sends what the player did — "move forward, look here, fire" — never where it ended up.

static var _member_cache: Dictionary[Script, Array] = {}

## Tick this input applies to.
var tick: int = 0

## Seconds this input covers. Usually one tick. Sent so the server can reject a client claiming an
## oversized step, which would otherwise be a way to move further per tick than everyone else.
var delta: float = 0.0


func _write(_writer: GSNetWriter) -> void:
	push_error("GSNetInput._write() was not overridden.")


## Reads what [method _write] wrote. The default reads by [method _wire_layout].
func _read(reader: GSNetReader) -> void:
	var wire := GSNetInputWire.of(self)
	if wire.names.is_empty():
		push_error("GSNetInput._read() was not overridden.")
	else:
		wire.read_fields(reader, self)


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
	for member_name: StringName in _member_names():
		var member: Variant = get(member_name)
		if member is Object and (member as Object).has_method(&"neutralise"):  # perf-lint: allow dynamic_call only for a silent player's input, members are the game's
			(member as Object).call(&"neutralise")  # perf-lint: allow dynamic_call only for a silent player's input, members are the game's


## This input's script variables that can hold an object, read once per script: a silent player's input
## is neutralised every tick, and listing or trying every property each time cost more than the work.
func _member_names() -> Array[StringName]:
	var script: Script = get_script()
	if _member_cache.has(script):
		return _member_cache[script]
	var names: Array[StringName] = []  # perf-lint: allow alloc once per script, then cached
	for prop in get_property_list():
		# An untyped variable is TYPE_NIL.
		if int(prop["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE and int(prop["type"]) in [TYPE_OBJECT, TYPE_NIL]:
			names.append(StringName(prop["name"]))  # perf-lint: allow alloc once per script, then cached
	_member_cache[script] = names
	return names


func write(writer: GSNetWriter) -> void:
	writer.write_uint(tick, 32)
	# Quantised: a delta outside this range is not a real frame time, and accepting
	# one lets a client claim a 10-second step and move accordingly.
	writer.write_float_range(delta, 0.0, 0.5, 12)
	_write(writer)


func read(reader: GSNetReader) -> void:
	tick = reader.read_uint(32)
	delta = reader.read_float_range(0.0, 0.5, 12)
	_read(reader)


## Clamps the base fields, then the subclass's.
func sanitise(tick_rate: int) -> void:
	# A client's delta must be close to one tick. Larger means it is claiming more
	# simulation than time has passed; smaller is harmless but pointless.
	var nominal := 1.0 / float(maxi(1, tick_rate))
	delta = clampf(delta, 0.0, nominal * 2.0)
	_sanitise()


## Rounds this input in place to exactly what the server will decode: written and read back through the
## wire format. The server simulates on the rounded command; simulating on the raw one drifts on
## every turning tick. By a layout it is read into a new command, so what is not sent has its default, as on the server.
func round_trip() -> void:
	var wire := GSNetInputWire.of(self)
	if not wire.describes():
		var in_place := GSNetWriter.new(32)
		write(in_place)
		read(GSNetReader.new(in_place.to_bytes()))
		return
	var fresh: GSNetInput = (get_script() as Script).new()
	if wire.round_trip(self, fresh):
		return
	var writer := GSNetWriter.new(32)
	write(writer)
	fresh.read(GSNetReader.new(writer.to_bytes()))
	wire.adopt(self, fresh)


## A copy of this input with [method _neutralise] applied, for [param p_tick].
func neutralised(p_tick: int) -> GSNetInput:
	var copy: GSNetInput = (get_script() as Script).new()
	var wire := GSNetInputWire.of(copy)
	if not wire.copy(self, copy):
		var writer := GSNetWriter.new(32)
		write(writer)
		if wire.is_native():
			wire.read_one(writer.to_bytes(), copy)
		else:
			copy.read(GSNetReader.new(writer.to_bytes()))
	copy.tick = p_tick
	copy._neutralise()
	return copy


func equals(other: GSNetInput) -> bool:
	if other == null:
		return false
	return _equals(other)


func _to_string() -> String:
	return "GSNetInput(tick %d)" % tick


## Most inputs one batch carries. Four bits of count.
const BATCH_MAX := 15

## The highest tick a batch can hold: its first tick is written in 32 bits.
const MAX_TICK := 0xFFFFFFFF

## Writes [param inputs] (oldest first, ticks ascending) as one batch: a count, the first tick in full
## and each later one as the step from the one before, then each input's delta and fields.
static func write_batch(writer: GSNetWriter, inputs: Array) -> void:
	if not inputs.is_empty() and GSNetInputWire.of(inputs[-1]).write_batch(writer, inputs, BATCH_MAX):
		return
	var count := mini(inputs.size(), BATCH_MAX)
	var first := inputs.size() - count
	writer.write_uint(count, 4)

	var previous := -1
	for i in range(first, inputs.size()):
		var input: GSNetInput = inputs[i]
		if previous < 0:
			writer.write_uint(input.tick, 32)
		else:
			writer.write_varint(maxi(1, input.tick - previous))
		previous = input.tick
		writer.write_float_range(input.delta, 0.0, 0.5, 12)
		input._write(writer)


## Reads what [method write_batch] wrote, building each input with [param make] (a [Callable] returning
## a new instance of the game's subclass). Oldest first. Untrusted: the count is four bits, a tick step
## is at least one, and a batch that runs out part-way, or steps past 32 bits, returns what was read whole before it.
static func read_batch(reader: GSNetReader, make: Callable) -> Array[GSNetInput]:
	var out: Array[GSNetInput] = []
	var count := reader.read_uint(4)
	if count == 0:
		return out
	var tick := -1
	var input: GSNetInput = make.call()  # perf-lint: allow dynamic_call the input factory is a Callable the game supplies
	var wire := GSNetInputWire.of(input)
	if wire.is_native():
		out.assign(wire.read_batch(reader, count, input, make))
		return out

	for i in range(count):
		if tick < 0:
			tick = reader.read_uint(32)
		else:
			# Bounded first: a varint holds 64 bits, so the sum could wrap to a tick before the last one.
			var step := maxi(1, reader.read_varint())
			if step > MAX_TICK - tick:
				break
			tick += step

		if i > 0:
			input = make.call()  # perf-lint: allow dynamic_call the input factory is a Callable the game supplies
		input.tick = tick
		input.delta = reader.read_float_range(0.0, 0.5, 12)
		input._read(reader)

		if not reader.ok():
			break

		out.append(input)

	return out


## A client's queue of inputs, on both sides of the connection. On the client it is the replay history
## for reconciliation.
class Buffer extends RefCounted:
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

	## gs-sim's queue over this buffer's own members: the order, the late and the double, the arrival lead.
	static var _queue: Object = ClassDB.instantiate(&"GSSimNetServerTick")

	func _init(p_capacity: int = 120) -> void:
		capacity = p_capacity

	## Adds an input, keeping the buffer ordered and bounded. A server reading a packet of
	## resent inputs calls [method push_batch], which measures the arrival lead on its newest only.
	func push(input: GSNetInput) -> GSResult:
		return _said(_queue.offer(self, input), input)

	## Adds one packet's inputs, oldest first as [method GSNetInput.read_batch] returns them.
	## Copies of ticks already simulated are skipped, not counted late; the packet's own (newest)
	## input is always pushed, and is the only one the arrival lead is measured on.
	func push_batch(inputs: Array) -> GSResult:
		return _said(_queue.offer_batch(self, inputs), null if inputs.is_empty() else inputs[-1])

	func _said(code: int, input: GSNetInput) -> GSResult:
		if code == 0:
			return GSResult.fail(
				GSError.CODE_STATE,
				"Input arrived too late.",
				"tick %d, already at %d" % [input.tick, _last_consumed_tick]
			)
		return GSResult.success(code == 2)

	## The newest tick handed to the simulation, or -1. A server reading a batch of
	## resent inputs skips the copies at or before it rather than counting each as late.
	func last_consumed_tick() -> int:
		return _last_consumed_tick

	## Up to [param count] inputs at or before [param upto_tick], oldest first: what a
	## client resends with every packet. See [method GSNetInput.write_batch].
	func recent(count: int, upto_tick: int) -> Array[GSNetInput]:
		var end: int = _queue.first_from(_inputs, upto_tick + 1)
		return _inputs.slice(maxi(0, end - maxi(0, count)), end)

	## Takes the input for a tick, or null.
	func take(tick: int) -> GSNetInput:
		return _queue.take(self, tick)

	## The input for a tick without removing it. For client-side replay.
	func peek(tick: int) -> GSNetInput:
		var at: int = _queue.first_from(_inputs, tick)
		return _inputs[at] if at < _inputs.size() and _inputs[at].tick == tick else null

	## The newest input for a tick before [param tick], or null when there is none.
	func latest_before(tick: int) -> GSNetInput:
		var at: int = _queue.first_from(_inputs, tick)
		if at > 0:
			return _inputs[at - 1]
		return _acknowledged if _acknowledged != null and _acknowledged.tick < tick else null

	## Inputs from [param from_tick] onward, in order. The replay set.
	func since(from_tick: int) -> Array[GSNetInput]:
		return _inputs.slice(_queue.first_from(_inputs, from_tick))

	## Drops inputs the server has confirmed. Client-side. Anything at or before the acknowledged tick has
	## been applied authoritatively and will never be replayed again.
	func acknowledge(tick: int) -> int:
		var removed: int = _queue.first_from(_inputs, tick + 1)
		if removed == 0:
			return 0
		_acknowledged = _inputs[removed - 1]
		_inputs.assign(_inputs.slice(removed))
		if mirror != null:
			mirror.acknowledge_inputs(tick)
		return removed

	## Records that a tick had no input available. The server repeats the last input rather than
	## simulating nothing: a player whose packet was lost should keep moving in a straight line for a
	## tick, not stop dead and then jerk forward.
	func note_starved() -> void:
		starved_count += 1

	func newest() -> GSNetInput:
		return _inputs[_inputs.size() - 1] if not _inputs.is_empty() else null

	func oldest() -> GSNetInput:
		return _inputs[0] if not _inputs.is_empty() else null

	func size() -> int:
		return _inputs.size()

	func is_empty() -> bool:
		return _inputs.is_empty()

	func clear() -> void:
		_inputs.clear()
		if mirror != null:
			mirror.clear_inputs()
		_acknowledged = null
		_last_consumed_tick = -1
		_newest_tick = -1
		_lead_min = LEAD_NONE
		_lead_input_tick = -1

	## The least arrival lead since the last call, as [code]Vector2i(lead, input_tick)[/code],
	## and starts the next measurement; [code]Vector2i(LEAD_NONE, -1)[/code] when no new input
	## has arrived since. Server side; [GSNetManager] sends it to a client that reads it.
	func take_lead_sample() -> Vector2i:
		var out := Vector2i(_lead_min, _lead_input_tick)
		_lead_min = LEAD_NONE
		_lead_input_tick = -1
		return out

	## How many ticks of input are queued ahead of the simulation. The number to watch on a server:
	## consistently zero means clients are running too close and their inputs arrive late; consistently
	## large means they are too far ahead and paying unnecessary input latency.
	func depth(current_tick: int) -> int:
		return _inputs.size() - int(_queue.first_from(_inputs, current_tick))

	func describe() -> Dictionary:
		return {
			"queued": _inputs.size(),
			"last_consumed": _last_consumed_tick,
			"starved": starved_count,
			"late": late_count,
			"duplicates": duplicate_count,
		}
