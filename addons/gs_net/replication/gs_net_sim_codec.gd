class_name GSNetSimCodec
extends RefCounted
## GameSpice Sim's snapshot codec ([code]GSSimSnapshotCodec[/code]): [method GSNetBehaviour._encode] and [method GSNetBehaviour.read_state]
## in Rust, the whole loop over a behaviour's declarations. A value only a [GSNetVar] codec converts (custom, string, unusual type) comes back
## through [method GSNetBehaviour._codec_read] and [method GSNetBehaviour._codec_write]. docs/native.md.

const CLASS := &"GSSimSnapshotCodec"

## [code]read_state[/code]'s stops; the crate's [code]Stop[/code].
const TRUNCATED_HEADER := 1
const TRUNCATED_ENTRY := 2
const UNKNOWN_INDEX := 3
const TRUNCATED_VALUE := 4


## The codec of [param behaviour] (a [GSNetBehaviour], typed as Node so this file and the behaviour do not keep each other's parsers alive),
## its declarations registered and bound to their config.
static func create(behaviour: Node) -> Object:
	var codec: Object = ClassDB.instantiate(CLASS)
	var rows: Array = []
	for declaration: GSNetVar in behaviour.net_vars:
		rows.append(spec_row(declaration, 0))
	codec.call(&"set_spec", rows)
	var hooks := PackedByteArray([
		int(not behaviour._overrides(&"_net_read_property")),
		int(not behaviour._overrides(&"_net_write_property")),
		int(behaviour.listens_state_applied()),
	])
	codec.call(&"set_layout", behaviour.net_vars, behaviour.state_groups, hooks)
	return codec


## One declaration in [method GSNetVar.write]'s terms: the row GameSpice Net's own native core
## reads too ([method GSNetBehaviour._native_spec]), [param slot] its property's slot there.
static func spec_row(declaration: GSNetVar, slot: int) -> PackedFloat64Array:
	return PackedFloat64Array([
		declaration.type, declaration.audience, declaration.max_rate, declaration.epsilon,
		1.0 if declaration.on_spawn_only else 0.0, declaration.bit_width,
		declaration.min_value, declaration.max_value, declaration._extent(),
		declaration._position_bits(), declaration._max_speed(), declaration._velocity_bits(),
		declaration._rotation_bits(), slot, declaration.length,
	])


## What a failed [code]read_state[/code] ([param code], negative) means for [param net_vars].
static func failure(code: int, net_vars: Array[GSNetVar]) -> GSResult:
	var index := -code >> 3
	match -code & 7:
		TRUNCATED_HEADER:
			return GSResult.fail(GSError.CODE_PARSE, "Truncated state header.")
		TRUNCATED_ENTRY:
			return GSResult.fail(GSError.CODE_PARSE, "Truncated state entry.")
		UNKNOWN_INDEX:
			return GSResult.fail(
				GSError.CODE_VERSION,
				"State references an unknown property index.",
				"index %d, this behaviour has %d — the peers' declarations differ"
					% [index, net_vars.size()]
			)
	return GSResult.fail(
		GSError.CODE_PARSE, "Truncated property value.", String(net_vars[index].property)
	)
