@tool
extends "gs_net_behaviour_state.gd"

## The per-peer half of [GSNetBehaviour]: what each peer is believed to hold, acked, trimmed and forgotten.

## The manager's snapshot core ([code]GSSimNetCore[/code]) once it holds this behaviour's send
## records, so that the record methods answer from it. Set by the core.
var _native_core: Object = null


## Forgets everything recorded for one peer.
##
## Called on disconnect; otherwise the core keeps the peer's record for the entity's lifetime, a leak proportional to everyone who ever connected.
func forget_peer(peer_id: int) -> void:
	if _native_core != null:
		_native_core.forget_view(self, peer_id)


## What is known about one peer. For diagnostics and tests.
func peer_view_state(peer_id: int) -> Dictionary:
	if _native_core != null:
		return _native_core.view_state(self, peer_id)
	return {}


## Forgets what a peer is known to have, so the next collection sends everything.
##
## For a re-established connection: a delta against its old record would be meaningless. With no argument it forgets every peer and the receive-side record too.
func reset_baseline(peer_id: int = -1) -> void:
	if _native_core != null:
		_native_core.forget_view(self, peer_id)
	if peer_id < 0:
		_baseline.clear()
		_read_now.clear()


## What the core believes one peer holds, property by property, or an empty dictionary. For tests. A fresh view reads as none.
func peer_view_snapshot(peer_id: int) -> Dictionary:
	if _native_core != null:
		return _native_core.view_snapshot(self, peer_id)
	return {}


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
