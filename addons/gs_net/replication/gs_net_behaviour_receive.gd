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
	var count: int = _sim_codec.call(&"read_state", self, reader, tick, rewind)
	if count < 0:
		return GSNetSimCodec.failure(count, net_vars)
	return GSResult.success(count)


## The value of declaration [param index], which only its [GSNetVar] reads (a custom codec, a string).
func _codec_read(index: int, reader: GSNetReader) -> Variant:
	return net_vars[index].read(reader)


## [param value] as declaration [param index] writes it after [param pad] zero bits: [code][bytes, end bit][/code].
func _codec_write(index: int, value: Variant, pad: int) -> Array:
	var writer := GSNetWriter.new(64)
	if pad > 0:
		writer.write_bits(0, pad)
	net_vars[index].write(writer, value)
	return [writer.to_bytes(), writer.bit_length()]


## What [method read_state] does for an entity a snapshot listed as unchanged: exactly a read of zero properties (see [code]docs/wire.md#unchanged-entities[/code]), so every consumer downstream sees what it saw for an empty body.
func apply_unchanged(tick: int, rewind: bool = false) -> void:
	_sim_codec.call(&"read_nothing", self, tick, rewind)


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
