@tool
extends "gs_net_manager_wire.gd"

## The native send ledger: gs-sim keeps every peer's acknowledgements, feature flags and budget counters
## between snapshots, so a snapshot is one submit and one finish in the core rather than a job, a
## record and a result per peer. The bytes are those of [method GSNetManager._send_snapshots_native]'s other paths.

const _LEDGER_FLAG_COMPACT := 1
const _LEDGER_FLAG_LEADS := 2

## Acks the core has not taken yet, (peer, tick, ring size) each; kept only while [member _ledger_live].
var _ledger_acks := PackedInt64Array()
var _ledger_live: bool = false
## Peer -> its first owned identity, for as long as the registry's owners stay as they were.
var _ledger_observers: Dictionary[int, GSNetIdentity] = {}
var _ledger_owners_at: int = -1


## Whether [param core] can count the sends: it has the ledger, and nothing it would step over is
## replaced by a game (a subclassed manager, budget, stats or message registry keeps the script path).
## The manager is compared by its class name: naming its class here, in one of its own bases, makes Godot
## compile the whole chain twice. A subclass has another name, or none.
func _ledger_ok(core: Object) -> bool:
	return (GSNetConfig.native_submit_batch
		and (get_script() as Script).get_global_name() == &"GSNetManager" and budget.get_script() == GSNetBudget
		and stats.get_script() == GSNetStats and messages.get_script() == GSNetMessageRegistry
		and core.has_method(&"submit_ledger"))  # perf-lint: allow dynamic_call once a snapshot tick; an older native core lacks the ledger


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
func _send_ledger(core: Object, phase: int, period: int, context: Dictionary) -> int:  # perf-lint: allow untyped_array the interest strategy's own mixed context
	var started := Time.get_ticks_usec()
	var version := messages.peers_version
	if _ledger_owners_at != registry.owners_version:
		_ledger_owners_at = registry.owners_version
		_ledger_observers.clear()
	var observers: Array = []  # perf-lint: allow all once a snapshot tick; the native core takes plain VarArrays (a typed array fails the call)
	var loads: Array = []  # perf-lint: allow all once a snapshot tick; plain VarArray for the native core
	var rows := PackedInt64Array()  # perf-lint: allow alloc once a snapshot tick, handed to the native core
	for peer_id in _peers:
		if phase >= 0 and posmod(peer_id, period) != phase:
			continue
		var kept: GSNetBudget.PeerBudget = budget._peers.get(peer_id)
		if kept == null or kept._ledger != core or kept._ledger_at != version:
			_ledger_load(core, loads, peer_id, version)
		var observer: Variant = _ledger_observers.get(peer_id)  # perf-lint: allow all may be a freed node, which a typed variable refuses
		if not is_instance_valid(observer):
			observer = _observer_for(peer_id)
			_ledger_observers[peer_id] = observer
		observers.append(observer)
		var lead := Vector2i(GSNetInput.Buffer.LEAD_NONE, -1)
		var buffer: GSNetInput.Buffer = _input_buffers.get(peer_id)
		if buffer != null:
			lead = buffer.take_lead_sample()
		rows.append(peer_id)
		rows.append(lead.x)
		rows.append(lead.y)
	var submit_at := Time.get_ticks_usec()
	_snapshot_interest_usec_total += submit_at - started
	var asked := PackedInt64Array([config.per_client_budget, GSNetInput.Buffer.LEAD_NONE])  # perf-lint: allow alloc once a snapshot tick
	var queued: int = core.submit_ledger(asked, _ledger_acks, loads, rows, observers)  # perf-lint: allow dynamic_call the core is a native object the game makes; one call a snapshot tick
	_ledger_acks.clear()
	_ledger_live = true
	var finish_at := Time.get_ticks_usec()
	_snapshot_submit_usec_total += finish_at - submit_at
	var result: Array = core.finish_ledger()  # perf-lint: allow all mixed VarArray; the core is a native object the game makes; one call a snapshot tick
	var apply_at := Time.get_ticks_usec()
	_snapshot_join_usec = apply_at - finish_at
	_snapshot_join_usec_total += _snapshot_join_usec
	_ledger_apply(result, context)
	_snapshot_apply_usec_total += Time.get_ticks_usec() - apply_at
	if queued != observers.size():
		GSLog.error(CHANNEL, "the native core queued fewer peers than submitted", {  # perf-lint: allow alloc error path only
			"queued": queued, "peers": observers.size()})
		for peer_id in _peers:
			budget.release_ledger(peer_id)
	return queued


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
func _ledger_apply(result: Array, context: Dictionary) -> void:  # perf-lint: allow untyped_array the core's mixed result, once a snapshot tick
	var edges: PackedInt64Array = result[3]
	for at in range(0, edges.size(), 5):
		GSNetBudget.log_starving(edges[at], edges[at + 1] != 0, edges[at + 2], edges[at + 3],
			config.per_client_budget, edges[at + 4])
	var cap := config.entity_cap()
	var caps: PackedInt64Array = result[4]
	for at in range(0, caps.size(), 2):
		interest.note_cap(caps[at], caps[at + 1], cap, context)
	var totals: PackedInt64Array = result[2]
	snapshots_split += totals[0]
	unchanged_listed += totals[1]
	unchanged_bytes_saved += totals[2]
	input_leads_sent += totals[3]
	if not _warned_oversize and totals[4] >= 0:
		_warn_oversize(totals[4], totals[5])
	largest_part_bytes = maxi(largest_part_bytes, totals[6])
	var to: PackedInt64Array = result[0]
	var payloads: Array = result[1]  # perf-lint: allow untyped_array the core returns a plain VarArray
	if to.is_empty():
		return
	stats.note_sent_many(totals[7], to.size(), totals[8])
	var probing := GSNetCostProbe.active()
	var index := 0
	for payload: PackedByteArray in payloads:
		send_fn.call(to[index], payload, GSNetMessage.Delivery.UNRELIABLE)  # perf-lint: allow dynamic_call the transport is a Callable the game supplies
		index += 1
		if probing:
			GSNetCostProbe.note(&"snapshot", GSNetCostProbe.OUT, payload.size())


## Said once a run: an entity no part can hold.
func _warn_oversize(net_id: int, bytes: int) -> void:
	_warned_oversize = true
	var big := registry.get_identity(net_id)
	GSLog.warn(CHANNEL, "an entity's state alone is bigger than the snapshot MTU; it is sent oversized", {  # perf-lint: allow alloc said once a run
		"net_id": net_id, "prefab": str(big.prefab_id) if big != null else "",  # perf-lint: allow string_build said once a run
		"bytes": bytes, "mtu": config.mtu,
	})
