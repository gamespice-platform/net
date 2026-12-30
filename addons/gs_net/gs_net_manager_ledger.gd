@tool
extends "gs_net_manager_state.gd"

## The native send ledger: gs-sim keeps every peer's acknowledgements, feature flags and budget counters
## between snapshots, so a snapshot is one submit and one finish in the core rather than a job, a
## record and a result per peer.

const _LEDGER_FLAG_COMPACT := 1
const _LEDGER_FLAG_LEADS := 2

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


## Appends what the core does not hold of [param peer_id] to [param loads]: a peer's first send, and the first after
## the script read or changed its record or its build announced other features.
func _ledger_load(core: Object, loads: Array, peer_id: int, version: int) -> void:  # perf-lint: allow untyped_array a mixed VarArray for the native core
	var record := budget.record(peer_id)
	if record._native != null and record._native != core:
		budget.for_peer(peer_id)
	var fresh := record._native != core
	var flags := 0
	if messages.peer_supports(peer_id, GSNetMessageRegistry.FEATURE_UNCHANGED_RUNS):
		flags |= _LEDGER_FLAG_COMPACT
	if messages.peer_supports(peer_id, GSNetMessageRegistry.FEATURE_INPUT_LEAD):
		flags |= _LEDGER_FLAG_LEADS
	var values := PackedFloat64Array([  # perf-lint: allow alloc only for a peer the core does not hold
		int(_acks.get(peer_id, 0)), 1.0 if bool(_ack_wired.get(peer_id, false)) else 0.0, flags,
	])
	values.append_array(record.ledger_counters())
	loads.append(peer_id)
	loads.append(values)
	loads.append(acked_ring(peer_id))
	loads.append(record.accumulators if fresh else null)
	loads.append(record.starved_ticks if fresh else null)
	record._native = core
	record._ledger = core
	record._ledger_at = version


## Sends [code]finish_ledger[/code]'s payloads and adds up what the script still reports.
# native-twin: GSSimNetFrame.ledger_apply
func _ledger_apply(result: Array, context: Dictionary) -> void:  # perf-lint: allow untyped_array the core's mixed result, once a snapshot tick
	_net_frame.ledger_apply(self, result, context, GSNetBudget, GSNetCostProbe, GSNetMessage.Delivery.UNRELIABLE)


## Said once a run: an entity no part can hold.
func _warn_oversize(net_id: int, bytes: int) -> void:
	_warned_oversize = true
	var big := registry.get_identity(net_id)
	GSLog.warn(CHANNEL, "an entity's state alone is bigger than the snapshot MTU; it is sent oversized", {  # perf-lint: allow alloc said once a run
		"net_id": net_id, "prefab": str(big.prefab_id) if big != null else "",  # perf-lint: allow string_build said once a run
		"bytes": bytes, "mtu": config.mtu,
	})
