@tool
extends "gs_net_behaviour_state.gd"

## The per-peer half of [GSNetBehaviour]: what each peer is believed to hold, acked, trimmed and forgotten.

## The manager's snapshot core ([code]GSSimNetCore[/code]) once it holds this behaviour's send
## records, so that the record methods answer from it. Set by the core.
var _native_core: Object = null


func describe() -> Dictionary:
	var properties := []
	for declaration in net_vars:
		properties.append({
			"property": String(declaration.property),
			"type": GSNetVar.Type.keys()[declaration.type],
			"bits": declaration.estimated_bits(),
			"audience": GSNetVar.Audience.keys()[declaration.audience],
		})

	return {
		"node": name,
		"bound": _registered,
		"vars": properties,
	}
