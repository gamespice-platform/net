@tool
extends "gs_net_manager_ledger.gd"

## Which peers get a snapshot this tick, built by gs-sim's [code]GSSimNetCore[/code].

## Builds and sends a snapshot to every peer, filtered and prioritised per peer.
## [param phase] and [param period]: only the peers whose id falls on this phase, when
## snapshots are staggered ([member GSNetConfig.stagger_snapshots]); -1 is every peer.
func _send_snapshots(
	tick: int, identities: Array[GSNetIdentity], phase: int = -1, period: int = 1
) -> void:
	_last_snapshot_tick = tick
	if not send_fn.is_valid() or (config.skip_idle_snapshots and not _peer_due(phase, period)):
		snapshot_sent.emit(tick, 0)
		return
	# The clock read once for the whole snapshot, for interest's cache and every rate limit:
	# read per peer, two peers either side of a millisecond could be answered differently.
	var now_ms := tick * 1000 / config.tick_rate if config.snapshot_clock_from_tick else Time.get_ticks_msec()
	var context := {"tick": tick, "config": config, "now_ms": now_ms}
	# The budget's window too, until the snapshot is sent.
	budget.snapshot_now_ms = now_ms
	var started := Time.get_ticks_usec()
	var core := _core_for_snapshot()
	interest.native_core = core

	# The core ranks a stock strategy itself and then reads positions itself. A strategy a game replaced
	# is asked per peer, and from here to the thaw every question it answers is about one instant.
	var ranks := interest.native_interest_ok()
	if not ranks:
		for identity in identities:
			identity.freeze_position()
	interest._prepare(identities, context)
	if not ranks:
		interest.index_snapshot(identities)
	var begin_at := Time.get_ticks_usec()
	_ph_prepare_usec += begin_at - started
	_ph_snapshots += 1

	# No world-wide baseline snapshot: with interest management no two peers were sent the same
	# entities, so a single baseline is a baseline for nobody. The core keeps one per peer.
	var ranking := {}
	if ranks:
		ranking = interest.native_config(config)
		ranking["starvation_ticks"] = budget.starvation_ticks
		ranking["starvation_weight"] = budget.starvation_weight
	core.set_interest(ranking)
	core.begin_snapshot(identities, PackedInt64Array([
		tick, now_ms, config.mtu, tick - config.ack_window_snapshots * config.ticks_per_snapshot(),
		_snapshot_workers(), GSNetIdentity.Authority.SHARED, _READS_NATIVE, 1 if ranks else 0,
		config.snapshot_part_cap(),
	]))
	_ph_begin_usec += Time.get_ticks_usec() - begin_at

	var sent_to := 0
	if ranks:
		sent_to = _send_ledger(core, phase, period, context)
	else:
		sent_to = _send_ranked_by_script(core, identities, phase, period, context)
		var thaw_at := Time.get_ticks_usec()
		interest.index_snapshot([])
		for identity in identities:
			identity.thaw_position()
		_ph_thaw_usec += Time.get_ticks_usec() - thaw_at
	budget.snapshot_now_ms = -1

	snapshot_sent.emit(tick, sent_to)


## [code]begin_snapshot[/code]'s read mode: the core reads every property from its behaviour itself.
const _READS_NATIVE := 1


## Whether any peer gets this snapshot: one at all, or, staggered, one on [param phase].
func _peer_due(phase: int, period: int) -> bool:
	if phase < 0:
		return not _peers.is_empty()
	for peer_id in _peers:
		if posmod(peer_id, period) == phase:
			return true
	return false


## The threads the core builds this snapshot on; 0 is the calling one.
func _snapshot_workers() -> int:
	if config.snapshot_workers == 0 or not GSParallel.available():
		return 0
	return GSParallel.resolve_workers(config.snapshot_workers)


## The snapshot core, made for the first snapshot unless a game installed its own.
func _core_for_snapshot() -> Object:
	if _native == null:
		_native = ClassDB.instantiate(&"GSSimNetCore")
		_native_note = "on (GameSpice Sim)"
	return _native


## Installs a snapshot core a game made itself (the methods of [code]GSSimNetCore[/code]); [param core] null goes back
## to GameSpice Sim's own. [param note] is what [method describe_lines] shows. Each core keeps its own record of what
## every peer was sent, so a new one sends everything again.
func set_native_core(core: Object, note: String) -> void:
	_ledger_off()
	if core != _native:
		for identity: GSNetIdentity in registry.all():
			for behaviour: GSNetBehaviour in identity.behaviours:
				behaviour._native_core = null
	_native = core
	_native_note = note


## The snapshot core in use, or null before the first snapshot.
func native_core() -> Object:
	return _native


## Where the snapshot core came from, "" before the first snapshot.
func native_note() -> String:
	return _native_note


## The peers of a snapshot whose interest strategy a game replaced: the strategy names each peer's
## entities in order, the core builds them all. Returns how many peers were sent to.
func _send_ranked_by_script(
	core: Object, identities: Array[GSNetIdentity], phase: int, period: int, context: Dictionary
) -> int:
	_ledger_off()
	var started := Time.get_ticks_usec()
	var to := PackedInt64Array()
	for peer_id in _peers:
		if phase >= 0 and posmod(peer_id, period) != phase:
			continue
		budget.begin_tick(peer_id)
		var ordered := _ranked_by_script(peer_id, identities, context)
		var lead := Vector2i(GSNetInput.Buffer.LEAD_NONE, -1)
		var buffer: GSNetInput.Buffer = _input_buffers.get(peer_id)
		if buffer != null:
			lead = buffer.take_lead_sample()
		var leads := lead.x != GSNetInput.Buffer.LEAD_NONE \
			and messages.peer_supports(peer_id, GSNetMessageRegistry.FEATURE_INPUT_LEAD)
		var ring := acked_ring(peer_id)
		var info := PackedInt64Array([
			peer_id, int(_acks.get(peer_id, 0)), 1 if bool(_ack_wired.get(peer_id, false)) else 0,
			1 if messages.peer_supports(peer_id, GSNetMessageRegistry.FEATURE_UNCHANGED_RUNS) else 0,
			budget.remaining(peer_id), 1 if leads else 0, lead.x, lead.y, ring.size(),
		])
		info.append_array(ring)
		var record := budget.for_peer(peer_id)
		core.submit_peer(ordered, info, record.accumulators, record.starved_ticks)
		to.append(peer_id)
	var join_at := Time.get_ticks_usec()
	_snapshot_interest_usec_total += join_at - started
	var results: Array = core.finish_snapshot()
	var apply_at := Time.get_ticks_usec()
	_snapshot_join_usec_total += apply_at - join_at
	for index in results.size():
		_apply_native_result(to[index], results[index])
	_snapshot_apply_usec_total += Time.get_ticks_usec() - apply_at
	return results.size()


## The entities the game's strategy wants [param peer_id] sent, in order, within both caps.
func _ranked_by_script(
	peer_id: int, identities: Array[GSNetIdentity], context: Dictionary
) -> Array[GSNetIdentity]:
	var observer := _observer_for(peer_id)
	var relevant := interest.relevant_for(observer, identities, peer_id, context)
	if interest.thins():
		var kept: Array[GSNetIdentity] = []
		interest.thin_into(kept, observer, relevant, peer_id, context)
		relevant = kept
	var scores := interest.scores_for(observer, relevant, context)
	# Both caps at once, see [method GSNetConfig.entity_cap]. Applied here, not by a score sort of our
	# own, because prioritise is what pins always_relevant.
	relevant = interest.prioritise(observer, relevant, config.entity_cap(), context, peer_id, scores)
	relevant = budget.accumulate(peer_id, relevant, scores)
	if config.peer_send_budget > 0 and relevant.size() > config.peer_send_budget:
		var kept: Array[GSNetIdentity] = []
		_within_send_budget(kept, relevant, observer)
		relevant = kept
	return relevant


## The first [member GSNetConfig.peer_send_budget] of [param ordered] into [param out], and every later
## one [param observer]'s owner owns. Those left out keep their accumulated priority and lead a later snapshot.
func _within_send_budget(out: Array[GSNetIdentity], ordered: Array[GSNetIdentity], observer: GSNetIdentity) -> void:
	var limit := config.peer_send_budget
	var owner_id := observer.owner_peer_id if observer != null else -1
	for i in ordered.size():
		var identity := ordered[i]
		if i < limit or (owner_id > 0 and identity.owner_peer_id == owner_id):
			out.append(identity)


## Sends one peer's build and records it. [param r] is a [code]finish_snapshot[/code] result.
func _apply_native_result(peer_id: int, r: Array) -> void:
	var record := budget.for_peer(peer_id)
	record.starved_this_tick += int(r[3])
	record.total_starved += int(r[3])
	record.bytes_this_second += int(r[4])
	if bool(r[5]):
		snapshots_split += 1
	unchanged_listed += int(r[6])
	unchanged_bytes_saved += int(r[7])
	input_leads_sent += int(r[8])
	if not _warned_oversize and int(r[9]) >= 0:
		_warn_oversize(int(r[9]), int(r[10]))
	var payloads: Array = r[1]
	var counts: PackedInt32Array = r[2]
	for index in payloads.size():
		var payload: PackedByteArray = payloads[index]
		send_fn.call(peer_id, payload, GSNetMessage.Delivery.UNRELIABLE)
		largest_part_bytes = maxi(largest_part_bytes, payload.size())
		budget.note_packet(peer_id, payload.size())
		stats.note_sent(payload.size(), counts[index])
		GSNetCostProbe.note(&"snapshot", GSNetCostProbe.OUT, payload.size())
