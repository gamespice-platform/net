extends "netcode_snapshot_batches.gd"

## Section of netcode_demo.gd: a command that declares its wire layout, read by hand, by layout in script and by gs-sim.


## The look and the buttons of [WireInput].
class WireLook extends RefCounted:
	var yaw := 0.0
	var pitch := 0.0
	var buttons := 0

	func neutralise() -> void:
		buttons = 0


## A game's command, as the first-person games write theirs, declaring its layout.
class WireInput extends GSNetInput:
	const F := GSNetReader.Field
	var move := Vector2.ZERO
	var look := WireLook.new()
	var weapon := 0
	var lagged := false
	var view_lag := 0
	var spanned := false
	var span := 0.0
	var fine := 0
	var targets: Array = []

	func _write(w: GSNetWriter) -> void:
		w.write_vector2_range(move, -1.0, 1.0, 10)
		w.write_angle(look.yaw, 12)
		w.write_float_range(look.pitch, -90.0, 90.0, 9)
		w.write_uint(look.buttons, 8)
		w.write_uint(5, 3)
		w.write_svarint(weapon)
		w.write_bool(lagged)
		if lagged:
			w.write_uint(view_lag, 6)
			w.write_bool(spanned)
			if spanned:
				w.write_float_range(span, 0.0, 1.0, 5)
		if look.buttons & 5 != 0:
			w.write_uint(fine, 6)
			w.write_angle(look.yaw, 16)
		w.write_bool(not targets.is_empty())
		if not targets.is_empty():
			w.write_varint(targets.size() - 1)
			for entry: Array in targets:
				w.write_varint(entry[0])
				w.write_varint(entry[1])
				w.write_bool(entry.size() == 4)
				for i in range(2, entry.size()):
					w.write_svarint(entry[i])

	func _wire_layout() -> PackedFloat64Array:
		return PackedFloat64Array([
			F.VEC2_RANGE, 10, -1, 1, F.ANGLE, 12, 0, 0, F.FLOAT_RANGE, 9, -90, 90, F.UINT, 8, 0, 0, F.UINT, 3, 0, 0,
			F.SVARINT, 0, 0, 0, F.FLAG, 3, 0, 0, F.UINT, 6, 0, 0, F.FLAG, 1, 0, 0, F.FLOAT_RANGE, 5, 0, 1,
			F.WHEN, 2, 7, 5, F.UINT, 6, 0, 0, F.ANGLE, 16, 0, 0,
			F.FLAG, 6, 0, 0, F.TUPLES, 5, 1, 0, F.VARINT, 0, 0, 0, F.VARINT, 0, 0, 0, F.FLAG, 2, 0, 0, F.SVARINT, 0, 0, 0, F.SVARINT, 0, 0, 0,
		])

	func _wire_names() -> PackedStringArray:
		return PackedStringArray([
			"move", "look:yaw", "look:pitch", "look:buttons", "", "weapon", "lagged", "view_lag", "spanned", "span",
			"", "fine", "look:yaw", "", "targets", "", "", "", "", ""])

	func state() -> Array:
		return [tick, delta, move, look.yaw, look.pitch, look.buttons, weapon, lagged, view_lag, spanned, span, fine, targets]


## The same command read field by field: the specification, and an override that must win over gs-sim.
class HandInput extends WireInput:
	func _read(r: GSNetReader) -> void:
		move = r.read_vector2_range(-1.0, 1.0, 10)
		look.yaw = r.read_angle(12)
		look.pitch = r.read_float_range(-90.0, 90.0, 9)
		look.buttons = r.read_uint(8)
		var _unnamed := r.read_uint(3)
		weapon = r.read_svarint()
		lagged = r.read_bool()
		if lagged:
			view_lag = r.read_uint(6)
			spanned = r.read_bool()
			if spanned:
				span = r.read_float_range(0.0, 1.0, 5)
		if look.buttons & 5 != 0:
			fine = r.read_uint(6)
			look.yaw = r.read_angle(16)
		if r.read_bool():
			var count := r.read_varint() + 1
			if count < 1 or count > r.bits_remaining():
				r.exhausted = true
				return
			for _i in count:
				var entry := [r.read_varint(), r.read_varint()]
				if r.read_bool():
					entry.append_array([r.read_svarint(), r.read_svarint()])
				targets.append(entry)


## A layout that disagrees with its _read: the buttons are read as the look's pitch.
class WrongInput extends HandInput:
	func _wire_names() -> PackedStringArray:
		var names := super()
		names[3] = "look:pitch"
		return names


## A command a layout can say whole: gs-sim writes it.
class SentInput extends GSNetInput:
	var move := Vector2.ZERO
	var look := WireLook.new()
	var weapon := -1
	var view_lag := -1
	var span := 0.0
	var fine := 0
	var local_note := ""

	func _write(w: GSNetWriter) -> void:
		w.write_vector2_range(move, -1.0, 1.0, 8)
		w.write_angle(look.yaw, 12)
		w.write_uint(look.buttons, 8)
		w.write_bool(weapon >= 0)
		if weapon >= 0:
			w.write_uint(weapon, 6)
		w.write_bool(view_lag >= 0)
		if view_lag >= 0:
			w.write_uint(view_lag, 6)
			w.write_float_range(span, 0.0, 1.0, 5)
		if look.buttons & 5 != 0:
			w.write_svarint(fine)

	func _wire_layout() -> PackedFloat64Array:
		return PackedFloat64Array([
			GSNetReader.Field.VEC2_RANGE, 8, -1.0, 1.0,
			GSNetReader.Field.ANGLE, 12, 0.0, 0.0,
			GSNetReader.Field.UINT, 8, 0.0, 0.0,
			GSNetReader.Field.FLAG, 1, 0.0, 0.0,
			GSNetReader.Field.UINT, 6, 0.0, 0.0,
			GSNetReader.Field.FLAG, 2, 0.0, 0.0,
			GSNetReader.Field.UINT, 6, 0.0, 0.0,
			GSNetReader.Field.FLOAT_RANGE, 5, 0.0, 1.0,
			GSNetReader.Field.WHEN, 1, 6.0, 5.0,
			GSNetReader.Field.SVARINT, 0, 0.0, 0.0,
		])

	func _wire_names() -> PackedStringArray:
		return ["move", "look:yaw", "look:buttons", "", "weapon", "", "view_lag", "span", "", "fine"]

	func state() -> Array:
		return [tick, delta, move, look.yaw, look.buttons, weapon, view_lag, span, fine, local_note]


## Overrides _write below the layout: its own must run.
class LoudInput extends SentInput:
	static var written := 0

	func _write(w: GSNetWriter) -> void:
		written += 1
		super(w)


## Writes what its layout cannot say: a weapon past 40 as none.
class ClampInput extends SentInput:
	func _wire_layout() -> PackedFloat64Array:
		return super()

	func _write(w: GSNetWriter) -> void:
		var held := weapon
		weapon = weapon if weapon <= 40 else -1
		super(w)
		weapon = held


func _random_sent_input(tick: int, input: SentInput) -> SentInput:
	input.tick = tick
	input.delta = _rng.randf_range(0.0, 0.5)
	input.move = Vector2(_rng.randf_range(-1.1, 1.1), _rng.randf_range(-1.1, 1.1))
	input.look.yaw = _rng.randf_range(-720.0, 720.0)
	input.look.buttons = _rng.randi_range(0, 255)
	input.weapon = _rng.randi_range(-1, 63)
	input.view_lag = _rng.randi_range(-1, 63)
	# Set with nothing to send it, too: the server then holds the default.
	input.span = _rng.randf()
	input.fine = _rng.randi_range(-900, 900)
	input.local_note = "mine"
	return input


## What commands of the script [param make] builds are after round_trip, neutralised and write_batch, from one seed.
func _sent_run(make: Callable) -> Array:
	_rng.seed = 4242
	var out: Array = []
	for i in 200:
		var inputs: Array[GSNetInput] = []
		for k in _rng.randi_range(0, 18):
			inputs.append(_random_sent_input(1000 + i * 40 + k * _rng.randi_range(1, 2), make.call()))
		var writer := GSNetWriter.new(32)
		writer.write_uint(1, i % 8 + 1)
		GSNetInput.write_batch(writer, inputs)
		writer.write_uint(5, 3)
		out.append([writer.to_bytes(), writer.bit_length()])
		var one := _random_sent_input(i, make.call())
		out.append((one.neutralised(i + 7) as SentInput).state())
		var look := one.look
		var yaw := look.yaw
		one.round_trip()
		out.append([one.state(), look != one.look, look.yaw == yaw])
	return out


func _test_input_sent() -> void:
	print("")
	print("[input written]")
	var was := GSNetInputWire.native
	var make := func() -> GSNetInput: return SentInput.new()
	GSNetInputWire.native = false
	var script := _sent_run(make)
	var clamped := _sent_run(func() -> GSNetInput: return ClampInput.new())
	GSNetInputWire.native = true
	var last: Array = script[-1]
	_check("round_trip leaves the caller's member and its own fields alone", last[1] and last[2] and last[0][-1] == "mine")
	var apart := _random_sent_input(5, SentInput.new())
	var sent := GSNetWriter.new()
	apart.write(sent)
	var served := SentInput.new()
	served.read(GSNetReader.new(sent.to_bytes()))
	apart.round_trip()
	served.local_note = "mine"
	_check("round_trip gives what the server reads", apart.state() == served.state())
	_check("a _write overridden below the layout runs", not GSNetInputWire.of(LoudInput.new()).writes())
	LoudInput.written = 0
	_random_sent_input(3, LoudInput.new()).round_trip()
	_check("once per round trip", LoudInput.written == 1)
	if not GSNetInputWire.of(SentInput.new()).is_native() or not ClassDB.class_exists(GSNetInputWire.WRITER_CLASS):
		_missing_native("gs-sim's command writing", 4)
		GSNetInputWire.native = was
		return
	_check("gs-sim writes a command its layout says whole", GSNetInputWire.of(SentInput.new()).writes())
	_check("and leaves one it does not to the script", not GSNetInputWire.of(ClampInput.new()).writes()
		and _sent_run(func() -> GSNetInput: return ClampInput.new()) == clamped)
	var _before: Variant = ClassDB.class_call_static(&"GSSimCalls", &"take")
	ClassDB.class_call_static(&"GSSimCalls", &"set_enabled", true)
	var native := _sent_run(make)
	ClassDB.class_call_static(&"GSSimCalls", &"set_enabled", false)
	var calls: Dictionary = ClassDB.class_call_static(&"GSSimCalls", &"take")
	_check("batches, silent copies and round trips are the script's to the bit", native == script)
	_check("one native call each", int(calls.get("GSSimInputWire.round_trip", 0)) == 200
		and int(calls.get("GSSimInputWire.copy", 0)) == 200)
	GSNetInputWire.native = was


func _random_wire_input(tick: int, input := WireInput.new()) -> WireInput:
	input.tick = tick
	input.delta = _rng.randf_range(0.0, 0.5)
	input.move = Vector2(_rng.randf_range(-1.0, 1.0), _rng.randf_range(-1.0, 1.0))
	input.look.yaw = _rng.randf_range(-360.0, 360.0)
	input.look.pitch = _rng.randf_range(-90.0, 90.0)
	input.look.buttons = _rng.randi_range(0, 255)
	input.weapon = _rng.randi_range(-5000, 5000)
	input.lagged = _rng.randf() < 0.6
	input.view_lag = _rng.randi_range(0, 63) if input.lagged else 0
	input.spanned = input.lagged and _rng.randf() < 0.5
	input.span = _rng.randf() if input.spanned else 0.0
	input.fine = _rng.randi_range(0, 63) if input.look.buttons & 5 != 0 else 0
	for _i in _rng.randi_range(-3, 3):
		input.targets.append([_rng.randi_range(0, 900), _rng.randi_range(0, 60)])
		if _rng.randf() < 0.5:
			input.targets[-1].append_array([_rng.randi_range(-900, 900), _rng.randi_range(-900, 900)])
	return input


## Every packet whole, the first few cut at every byte, and two whose tick steps run past 32 bits.
func _wire_packets() -> Array[PackedByteArray]:
	var packets: Array[PackedByteArray] = []
	for p in 200:
		var inputs: Array[GSNetInput] = []
		var tick := _rng.randi_range(0, 1 << 30)
		for _i in _rng.randi_range(0, 6):
			inputs.append(_random_wire_input(tick))
			tick += _rng.randi_range(1, 300)
		var w := GSNetWriter.new()
		GSNetInput.write_batch(w, inputs)
		packets.append(w.to_bytes())
		if p < 20:
			for size in w.to_bytes().size():
				packets.append(w.to_bytes().slice(0, size))
	for step: int in [0x7FFFFFFFFFFFFFFF, 0xFFFFFFFF]:
		var forged := GSNetWriter.new()
		forged.write_uint(2, 4)
		forged.write_uint(10, 32)
		for i in 2:
			if i > 0:
				forged.write_varint(step)
			forged.write_float_range(0.0, 0.0, 0.5, 12)
			_random_wire_input(0)._write(forged)
		packets.append(forged.to_bytes())
	return packets


## What each packet read as: the commands' fields, then whether it ran out and, when it did not, where reading stopped.
func _read_wire(packets: Array[PackedByteArray], make: Callable) -> Array[Array]:
	var out: Array[Array] = []
	for bytes in packets:
		var reader := GSNetReader.new(bytes)
		var fields: Array = []
		for input: WireInput in GSNetInput.read_batch(reader, make):
			fields.append(input.state())
		out.append([fields, reader.exhausted, -1 if reader.exhausted else reader.bit_position()])
	return out


func _test_input_wire() -> void:
	print("")
	print("[input wire]")
	var packets := _wire_packets()
	var was := GSNetInputWire.native
	var was_unpack := GSNetReader.native_unpack
	var make := func() -> GSNetInput: return WireInput.new()
	GSNetInputWire.native = false
	GSNetReader.native_unpack = false
	var hand := _read_wire(packets, func() -> GSNetInput: return HandInput.new())
	var script := _read_wire(packets, make)
	var held := _random_wire_input(77)
	var silent := (held.neutralised(78) as WireInput).state()
	GSNetInputWire.native = true
	GSNetReader.native_unpack = was_unpack
	_check("a declared layout reads what _read by hand does (%d packets)" % packets.size(), script == hand)
	_check("a silent player's copy keeps its look and drops its buttons", silent[0] == 78 and silent[3] != 0.0 and silent[5] == 0)
	_check("a _read overridden below the layout reads in script", not GSNetInputWire.of(HandInput.new()).is_native())
	var differing := 0
	for i in 50:
		differing += GSNetInputWire.differences(_random_wire_input(i, HandInput.new())).size()
	_check("differences() finds none between a layout and the _read it describes", differing == 0)
	var pressed := WrongInput.new()
	pressed.look.buttons = 200
	_check("and names the fields of a layout that is wrong", GSNetInputWire.differences(pressed) == PackedStringArray(["look:pitch"]))
	if not GSNetInputWire.of(WireInput.new()).is_native():
		_missing_native("gs-sim's command reading", 3)
	else:
		_native_wire(packets, script, held, silent)
	GSNetInputWire.native = was


func _native_wire(packets: Array[PackedByteArray], script: Array[Array], held: WireInput, silent: Array) -> void:
	var _before: Variant = ClassDB.class_call_static(&"GSSimCalls", &"take")
	ClassDB.class_call_static(&"GSSimCalls", &"set_enabled", true)
	var native := _read_wire(packets, func() -> GSNetInput: return WireInput.new())
	var copy := (held.neutralised(78) as WireInput).state()
	ClassDB.class_call_static(&"GSSimCalls", &"set_enabled", false)
	var calls: Dictionary = ClassDB.class_call_static(&"GSSimCalls", &"take")
	var same := 0
	var commands := 0
	var batches := 0
	for i in packets.size():
		same += int(native[i] == script[i])
		commands += (native[i][0] as Array).size()
		batches += int(not packets[i].is_empty() and (packets[i][0] & 15) != 0)
	print("    native against script: %d of %d packets the same, %d commands" % [same, packets.size(), commands])
	print("    calls: read_batch %d, read_one %d" % [
		calls.get("GSSimInputRead.read_batch", 0), calls.get("GSSimInputRead.read_one", 0)])
	_check("gs-sim reads every packet as the script does", same == packets.size() and commands > 0)
	_check("one native call per packet that holds commands (%d)" % batches,
		int(calls.get("GSSimInputRead.read_batch", 0)) == batches)
	_check("gs-sim's silent copy is the script's", copy == silent and int(calls.get("GSSimInputRead.read_one", 0)) == 1)


## gs-sim's snapshot core counting every peer's sends itself (gs_net_manager_ledger.gd) against GDScript: the same
## payloads, views and budgets. "held" reads the budgets every tenth tick, "cache" turns interest answers over.
func _test_send_ledger() -> void:
	print("")
	print("[send ledger]")
	if not ClassDB.class_has_method(&"GSSimNetCore", &"submit_ledger"):
		_missing_native("gs-sim's send ledger", 8)
		return
	for variant: String in ["", "thin", "cache", "held", "nan"]:
		_ledger_match(variant)
	_ledger_visibility()
	var calls := _ledger_match_calls()
	_check("one submit and one finish a snapshot (%s)" % [calls],
		int(calls.get("GSSimNetCore.submit_ledger", 0)) == 40 and int(calls.get("GSSimNetCore.finish_ledger", 0)) == 40)


func _ledger_match(variant: String) -> void:
	var serial: Dictionary = _threads_scenario("Ledger" + variant + "Off", 0, false, variant)
	var ledger := _ledger_scenario("Ledger" + variant + "On", variant)
	var apart := _first_difference(serial["payloads"], ledger["payloads"])
	var states := _first_difference(serial["normal_states"], ledger["normal_states"])
	_check("send ledger %s: the same payloads %s and views and budgets %s as GDScript" % [
			variant if variant != "" else "base", apart, states],
		(serial["payloads"] as Array).size() > 100 and apart == "" and states == "")


## The map's PVS with an installed core: the core must rank interest itself, walls included. Asked of gs-net's own
## class (never loaded here), the answer was no and every position, cluster and score stayed in GDScript.
func _ledger_visibility() -> void:
	_ledger_match("vis")
	var walls := _ledger_scenario("LedgerVisWalls", "vis")
	var open := _ledger_scenario("LedgerVisOpen", "")
	_check("the installed core ranks interest behind walls, and they hide something",
		bool(walls["interest_native"]) and _first_difference(walls["payloads"], open["payloads"]) != "")


func _ledger_match_calls() -> Dictionary:
	var _before: Variant = ClassDB.class_call_static(&"GSSimCalls", &"take")
	ClassDB.class_call_static(&"GSSimCalls", &"set_enabled", true)
	_ledger_scenario("LedgerCalls", "")
	ClassDB.class_call_static(&"GSSimCalls", &"set_enabled", false)
	return ClassDB.class_call_static(&"GSSimCalls", &"take")


func _ledger_scenario(label: String, variant: String) -> Dictionary:
	_scenario_install_core = true
	_scenario_core_class = &"GSSimNetCore"
	var out := _threads_scenario(label, 0, false, variant, true, true)
	_scenario_install_core = false
	_scenario_core_class = &""
	return out
