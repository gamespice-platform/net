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
		sent_to = _glue.send_ranked(self, core, identities, phase, period, context, GSNetInput.Buffer.LEAD_NONE,
			GSNetMessageRegistry.FEATURE_INPUT_LEAD, GSNetMessageRegistry.FEATURE_UNCHANGED_RUNS,
			GSNetCostProbe, GSNetCostProbe.OUT, GSNetMessage.Delivery.UNRELIABLE)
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
# native-twin: GSSimNetGlue.core_for_snapshot
func _core_for_snapshot() -> Object:
	return _glue.core_for_snapshot(self)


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

