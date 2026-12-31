@tool
extends "gs_net_manager_state.gd"

## The native send ledger: gs-sim keeps every peer's acknowledgements, feature flags and budget counters
## between snapshots, so a snapshot is one submit and one finish in the core rather than a job, a
## record and a result per peer.

## Acks the core has not taken yet, (peer, tick, ring size) each; kept only while [member _ledger_live].
var _ledger_acks := PackedInt64Array()
var _ledger_live: bool = false


## The script paths read [member _acks] themselves: nothing waits for the core any more.
func _ledger_off() -> void:
	if _ledger_live:
		_ledger_live = false
		_ledger_acks.clear()
		# Acks from here on never reach the core, so every peer is loaded again if it returns.
		for peer_id in _peers:
			budget.release_ledger(peer_id)


## A peer added under an id the core may still hold: its next send loads it again.
func _ledger_drop(peer_id: int) -> void:
	budget.release_ledger(peer_id)


## Every due peer of an open snapshot queued, built and sent. Returns how many.
# native-twin: GSSimNetGlue.send_ledger
func _send_ledger(core: Object, phase: int, period: int, context: Dictionary) -> int:  # perf-lint: allow untyped_array the interest strategy's own mixed context
	return _glue.send_ledger(self, core, phase, period, context, GSNetInput.Buffer.LEAD_NONE)


## Said once a run: an entity no part can hold.
func _warn_oversize(net_id: int, bytes: int) -> void:
	_warned_oversize = true
	var big := registry.get_identity(net_id)
	GSLog.warn(CHANNEL, "an entity's state alone is bigger than the snapshot MTU; it is sent oversized", {  # perf-lint: allow alloc said once a run
		"net_id": net_id, "prefab": str(big.prefab_id) if big != null else "",  # perf-lint: allow string_build said once a run
		"bytes": bytes, "mtu": config.mtu,
	})
