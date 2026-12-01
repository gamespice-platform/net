@tool
extends "gs_net_behaviour_native.gd"

## The receiving half of [GSNetBehaviour]: a snapshot's state read and applied, change handlers fired, a rewind
## restored, and a remote entity carried forward from what the server last said.


## Writes a property. Override to validate or to trigger side effects.
func _net_write_property(property: StringName, value: Variant) -> void:
	set(property, value)


## Reads properties and applies them, firing change handlers. Reachable from the network: an out-of-
## range index is a corrupt stream and stops the read, as continuing would decode the rest as the wrong
## type.
func read_state(reader: GSNetReader, tick: int, rewind: bool = false) -> GSResult:
	if _sim_codec != null and not reader.exhausted:
		return GSNetSimCodec.read_state(self, reader, tick, rewind)
	var count := reader.read_uint(6)

	if not reader.ok():
		return GSResult.fail(GSError.CODE_PARSE, "Truncated state header.")

	_read_now.clear()
	_read_changed = false
	_changed_groups = 0 if not state_groups.is_empty() else -1

	for _i in range(count):
		var index := reader.read_uint(6)

		if not reader.ok():
			return GSResult.fail(GSError.CODE_PARSE, "Truncated state entry.")

		if index >= net_vars.size():
			return GSResult.fail(
				GSError.CODE_VERSION,
				"State references an unknown property index.",
				"index %d, this behaviour has %d — the peers' declarations differ"
					% [index, net_vars.size()]
			)

		var declaration := net_vars[index]
		var value: Variant = declaration.read(reader)

		if not reader.ok():
			return GSResult.fail(
				GSError.CODE_PARSE, "Truncated property value.", String(declaration.property)
			)
		_apply_read(declaration, value)

	_finish_read(tick, rewind)
	return GSResult.success(count)


func _apply_read(declaration: GSNetVar, value: Variant) -> void:
	var property := declaration.property
	if not state_groups.is_empty():
		var old: Variant = _baseline.get(property)
		if not _baseline.has(property) or typeof(old) != typeof(value) or old != value:
			_read_changed = true
			if _changed_groups != -1:
				_changed_groups |= _group_bit(property)
	elif not _read_changed:
		# Type first: [code]==[/code] across types is a runtime error (gdscript-hazards.md).
		var old: Variant = _baseline.get(property)
		_read_changed = not _baseline.has(property) or typeof(old) != typeof(value) or old != value
	if declaration.change_handler.is_valid():
		var previous: Variant = _baseline.get(property)
		_net_write_property(property, value)
		_baseline[property] = value
		_read_now[property] = true
		declaration.change_handler.call(previous, value)  # perf-lint: allow dynamic_call the change handler is a Callable the game supplies
		return
	_net_write_property(property, value)
	_baseline[property] = value
	_read_now[property] = true


## The [member _changed_groups] bit of [param property] by [member state_groups]; 0 for an unknown one.
func _group_bit(property: StringName) -> int:
	if _group_bits.is_empty():
		for i in mini(net_vars.size(), state_groups.size()):
			_group_bits[net_vars[i].property] = 1 << state_groups[i]
	return int(_group_bits.get(property, 0))


## What [method read_state] does for an entity a snapshot listed as unchanged: exactly a read of zero properties (see [code]docs/wire.md#unchanged-entities[/code]), so every consumer downstream sees what it saw for an empty body.
func apply_unchanged(tick: int, rewind: bool = false) -> void:
	_read_now.clear()
	_changed_groups = 0 if not state_groups.is_empty() else -1
	if rewind:
		_finish_read(tick, true)
		return
	# [method _finish_read] without its rewind half: a still entity's snapshot, one call less per behaviour.
	_read_tick = tick
	_read_changed = false
	if _calls_state_applied(false):
		_net_state_applied(tick)


func _finish_read(tick: int, rewind: bool) -> void:
	if rewind:
		# A rewind rewrites every property: every group counts as changed.
		_changed_groups = -1
		# Everything the snapshot left out goes back to what the server last said, BEFORE
		# `_net_state_applied`, where games rewind their simulation from these properties.
		# [method GSNetBehaviour.authoritative_values] minus what this read carried, walked in place (no Dictionary per rewind).
		for declaration in net_vars:
			var property := declaration.property
			if _read_now.has(property) or not _baseline.has(property) or declaration.max_rate > 0.0:
				continue
			_net_write_property(property, _baseline[property])

	_read_tick = tick
	var calls := _calls_state_applied(rewind)
	_read_changed = false
	if calls:
		_net_state_applied(tick)


## Where a remote entity is at [param tick], from what the server last said: the last received [param
## property] carried along the last received [param velocity_property] (per second) for the ticks
## since, at most [member GSNetConfig.remote_extrapolation_sec].
func extrapolated_value(property: StringName, velocity_property: StringName, tick: int) -> Variant:
	if not _baseline.has(property):
		return null

	var heard: Variant = _baseline[property]
	var cap := _config.remote_extrapolation_sec if _config != null else 0.0

	if cap <= 0.0 or _read_tick < 0 or not _baseline.has(velocity_property):
		return heard

	var rate := float(_config.tick_rate)
	var seconds := clampf(float(tick - _read_tick), 0.0, cap * rate) / rate
	var velocity: Variant = _baseline[velocity_property]

	if heard is Vector3 and velocity is Vector3:
		return (heard as Vector3) + (velocity as Vector3) * seconds
	if heard is Vector2 and velocity is Vector2:
		return (heard as Vector2) + (velocity as Vector2) * seconds
	return heard


## [method GSNetBehaviour.authoritative_values], written into [param out] (overwriting what it
## holds for the same property): what the manager's receive path merges, without a dictionary per call.
func _authoritative_into(out: Dictionary) -> void:  # perf-lint: allow untyped_array the receive path's values are untyped, as [method authoritative_values] returns
	for declaration in net_vars:
		var property := declaration.property

		if not _baseline.has(property):
			# Never received: invisible to this peer, or not sent yet. Nothing to rewind to.
			continue

		if declaration.max_rate > 0.0 and not _read_now.has(property):
			continue

		out[property] = _baseline[property]
