@tool
extends "gs_net_manager_state.gd"

## The native send ledger: gs-sim keeps every peer's acknowledgements, feature flags and budget counters
## between snapshots, so a snapshot is one submit and one finish in the core rather than a job, a
## record and a result per peer.

## Acks the core has not taken yet, (peer, tick, ring size) each; kept only while [member _ledger_live].
var _ledger_acks := PackedInt64Array()
var _ledger_live: bool = false


## Said once a run: an entity no part can hold.
func _warn_oversize(net_id: int, bytes: int) -> void:
	_warned_oversize = true
	var big: GSNetIdentity = registry.get_identity(net_id)
	GSLog.warn(CHANNEL, "an entity's state alone is bigger than the snapshot MTU; it is sent oversized", {  # perf-lint: allow alloc said once a run
		"net_id": net_id, "prefab": str(big.prefab_id) if big != null else "",  # perf-lint: allow string_build said once a run
		"bytes": bytes, "mtu": config.mtu,
	})
