@tool
extends "gs_net_manager_wire.gd"

## Which peers get a snapshot this tick and how it is built: inline, pooled or native.

## Builds and sends a snapshot to every peer, filtered and prioritised per peer.
## [param phase] and [param period]: only the peers whose id falls on this phase, when
## snapshots are staggered ([member GSNetConfig.stagger_snapshots]); -1 is every peer.
func _send_snapshots(
	tick: int, identities: Array[GSNetIdentity], phase: int = -1, period: int = 1
) -> void:
	if config.skip_idle_snapshots and not _peer_due(phase, period):
		_last_snapshot_tick = tick
		snapshot_sent.emit(tick, 0)
		return
	# The clock read once for the whole snapshot, for interest's cache and every rate limit:
	# read per peer, two peers either side of a millisecond could be answered differently in
	# one snapshot, and a snapshot built on workers could not be compared with one built here.
	var now_ms := tick * 1000 / config.tick_rate if config.snapshot_clock_from_tick else Time.get_ticks_msec()
	var context := {"tick": tick, "config": config, "now_ms": now_ms}
	# The budget's window too, until the snapshot is sent.
	budget.snapshot_now_ms = now_ms
	var prep_started := Time.get_ticks_usec()

	var workers := _snapshot_workers()
	var pooled := workers > 0 and send_fn.is_valid() and not _peers.is_empty()
	var native := _native_for_snapshot()

	# A core that ranks interest and reads positions itself is the only reader, in begin_snapshot.
	var core_positions := _core_reads_positions(native)
	# Before [method GSNetInterest._prepare], which reads positions too (a grid indexes them): from here
	# to the thaw every interest question is about one instant. Inline: a transform read per entity per
	# peer was a third of a 100-player snapshot's interest.
	if not core_positions:
		for identity in identities:
			identity.freeze_position()

	interest._prepare(identities, context)
	if not core_positions:
		interest.index_snapshot(identities)
	var phase_at := Time.get_ticks_usec()
	_ph_prepare_usec += phase_at - prep_started
	_ph_snapshots += 1

	_last_snapshot_tick = tick

	# No world-wide baseline snapshot: with interest management no two peers were sent the same
	# entities, so a single baseline is a baseline for nobody. Baselines are per peer, see
	# [GSNetBehaviour.PeerView].

	var sent_to := 0

	# Each property read once for this snapshot rather than once per peer; see
	# [member GSNetBehaviour._snapshot_reads]. For workers, read all of them now.
	if native == null:
		for identity in identities:
			for behaviour in identity.behaviours:
				behaviour.begin_snapshot_reads(now_ms, pooled)
		var reads_done := Time.get_ticks_usec()
		_ph_reads_usec += reads_done - phase_at
		phase_at = reads_done

	if native != null:
		_snapshot_prep_usec_total += Time.get_ticks_usec() - prep_started
		sent_to = _send_snapshots_native(native, tick, identities, phase, period, context, workers)
	elif pooled:
		_snapshot_prep_usec_total += Time.get_ticks_usec() - prep_started
		sent_to = _send_snapshots_pooled(tick, identities, phase, period, context, workers)
	else:
		for peer_id in _peers:
			if phase >= 0 and posmod(peer_id, period) != phase:
				continue

			budget.begin_tick(peer_id)

			var observer := _observer_for(peer_id)
			var relevant := interest.relevant_for(
				observer, identities, peer_id, context
			)
			if interest.thins():
				var kept: Array[GSNetIdentity] = []
				interest.thin_into(kept, observer, relevant, peer_id, context)
				relevant = kept

			var scores := interest.scores_for(observer, relevant, context)

			# Both caps at once, see [method GSNetConfig.entity_cap]. Applied HERE, not by a score sort
			# of our own, because prioritise is what pins always_relevant and a plain sort would cut
			# the observer's own entity.
			relevant = interest.prioritise(
				observer, relevant, config.entity_cap(), context, peer_id, scores
			)
			relevant = budget.accumulate(peer_id, relevant, scores)
			if config.peer_send_budget > 0 and relevant.size() > config.peer_send_budget:
				var kept: Array[GSNetIdentity] = []
				_within_send_budget(kept, relevant, observer)
				relevant = kept

			var built_at := Time.get_ticks_usec()
			_ph_interest_usec += built_at - phase_at
			if _send_to_peer(peer_id, tick, relevant):
				sent_to += 1
			phase_at = Time.get_ticks_usec()
			_ph_build_usec += phase_at - built_at

	var thaw_at := Time.get_ticks_usec()
	if native == null:
		for identity in identities:
			for behaviour in identity.behaviours:
				behaviour.end_snapshot_reads()

	if not core_positions:
		interest.index_snapshot([])
		for identity in identities:
			identity.thaw_position()
	if pooled or native != null:
		for identity in _late_frozen:
			if is_instance_valid(identity):
				identity.thaw_position()
		_late_frozen.clear()
	_ph_thaw_usec += Time.get_ticks_usec() - thaw_at
	budget.snapshot_now_ms = -1

	snapshot_sent.emit(tick, sent_to)


## Whether the native core works out interest itself for this snapshot.
func _core_ranks_interest() -> bool:
	return config.native_interest and send_fn.is_valid() and interest.native_interest_ok()


## Whether [param core] takes every identity's position from its entity, so none is frozen for it:
## gs-sim's [code]GSSimNetCore[/code] with the interest in it and [member GSNetConfig.native_reads] on.
func _core_reads_positions(core: Object) -> bool:
	if core == null or config.native_reads == 0 or not _core_ranks_interest():
		return false
	return core.has_method(&"reads_positions")  # perf-lint: allow dynamic_call twice a snapshot, never per entity


## Whether any peer gets this snapshot: one at all, or, staggered, one on [param phase].
func _peer_due(phase: int, period: int) -> bool:
	if phase < 0:
		return not _peers.is_empty()
	for peer_id in _peers:
		if posmod(peer_id, period) == phase:
			return true
	return false


## The worker count this snapshot is built with: 0 (on the calling thread) unless
## [member GSNetConfig.snapshot_workers] asks, [method GSParallel.available] and the interest
## strategy allows. The reason it is 0 when asked for is logged once per change.
func _snapshot_workers() -> int:
	var reason := ""
	var workers := 0
	if config == null or config.snapshot_workers == 0:
		reason = "off"
	elif not GSParallel.available():
		reason = "no worker threads on this platform"
	elif interest == null or not interest.is_thread_safe():
		reason = "interest strategy %s is not thread-safe" % (
			interest.strategy_name if interest != null else "none")
	else:
		workers = GSParallel.resolve_workers(config.snapshot_workers)
	if reason != _snapshot_threads_reason:
		_snapshot_threads_reason = reason
		if reason != "off" and reason != "":
			_snapshot_threads_note = "snapshots are built inline (%s)" % reason
		elif reason == "":
			_snapshot_threads_note = (
				"snapshot workers active: %d; interest %s pooled; custom GSNetVar codecs pooled"
				% [workers, interest.strategy_name])
		if reason != "off":
			# INFO, once per change: an operator who turned this on wants to see it took or why not.
			GSLog.info(CHANNEL, _snapshot_threads_note, {
				"workers": workers, "asked": config.snapshot_workers if config != null else 0,
			})
	return workers


## The native core for this snapshot, made the first time [member GSNetConfig.native] is on,
## or null for the GDScript path. Turned off, the behaviours it held are handed back.
## A core that does not keep a lower [member GSNetConfig.max_snapshot_parts] is let go, until [member GSNetConfig.native]
## is turned off and on again.
func _native_for_snapshot() -> Object:
	if config == null or not config.native:
		if _native != null:
			_reset_send_views()
			_native = null
			_native_tried = false
			_native_note = "off"
		return null
	if _native == null and not _native_tried:
		_native_tried = true
		var res := GSNetNative.make_core(config)
		if res.ok:
			_reset_send_views()
			_native = res.value
			_native_note = "on (%s)" % GSNetNative.describe()["from"]
			GSLog.info(CHANNEL, "snapshots are built natively", GSNetNative.describe())
		else:
			_native_note = "asked, GDScript in use: %s" % res.error.message
			# A missing, mismatched or broken library on a desktop is a deployment fault; only a
			# platform that cannot load one (web, mobile) falls back quietly.
			var detail := {"reason": res.error.message}
			if GSPlatform.is_desktop():
				GSLog.warn(CHANNEL, "native snapshots unavailable; GDScript in use", detail)
			else:
				GSLog.info(CHANNEL, "native snapshots unavailable; GDScript in use", detail)
	if _native != null and not _core_keeps_part_cap(_native):
		_reset_send_views()
		_native = null
		_native_note = "off: this library splits into the wire's 16 parts whatever max_snapshot_parts says"
	return _native


## Whether [param core] keeps [member GSNetConfig.max_snapshot_parts]. A library older than
## [code]takes_part_cap[/code] always splits into up to the wire's 16, so it only does with no lower cap set.
func _core_keeps_part_cap(core: Object) -> bool:
	return (config.snapshot_part_cap() >= GSNetConfig.MAX_SNAPSHOT_PARTS
		or core.has_method(&"takes_part_cap"))  # perf-lint: allow dynamic_call once a snapshot, only with a lower cap


## Installs a snapshot core a game made itself (same methods as [GSNetNative]'s), or with [param core] null keeps snapshots
## in GDScript; [param note] is what [method describe_lines] shows. Sets [member GSNetConfig.native] to match. Send records
## reset only when the core changes, since each path keeps its own acks.
func set_native_core(core: Object, note: String) -> void:
	if config != null:
		config.native = core != null
	if core != _native:
		_reset_send_views()
	_native = core
	_native_tried = true
	_native_note = note


## The native snapshot core in use, or null while snapshots are built in GDScript.
func native_core() -> Object:
	return _native


## What happened to the native core ("on (...)", "off", why GDScript is in use), "" before the
## first snapshot asked for one.
func native_note() -> String:
	return _native_note


## Every behaviour's send records dropped, GDScript's and the native core's hold on them: each
## path keeps its own acks, so after a switch the other's are stale and everything is resent.
func _reset_send_views() -> void:
	for identity in registry.all():
		for behaviour in identity.behaviours:
			behaviour._native_core = null
			behaviour._views.clear()


## [method _send_snapshots]'s peers built by [param core]: interest and the budget's ranking
## here (or on [param workers] as the pooled path does), every peer's parts in the core, then
## sent in peer order. The same bytes as either GDScript path.
func _send_snapshots_native(
	core: Object, tick: int, identities: Array[GSNetIdentity], phase: int, period: int,
	context: Dictionary, workers: int
) -> int:
	var oldest_pending: int = tick - config.ack_window_snapshots * config.ticks_per_snapshot()
	# Before begin_snapshot, which reads each identity's interest fields once.
	var core_interest := _core_ranks_interest()
	var interest_cfg := interest.native_config(config) if core_interest else {}
	if config.native_interest and send_fn.is_valid() and not core_interest and not _interest_fallback_logged:
		_interest_fallback_logged = true
		GSLog.info(CHANNEL, "native_interest is on but this interest strategy is not portable; interest stays in GDScript")
	if core_interest:
		interest_cfg["starvation_ticks"] = budget.starvation_ticks
		interest_cfg["starvation_weight"] = budget.starvation_weight
	core.set_interest(interest_cfg)
	var begin_at := Time.get_ticks_usec()
	core.begin_snapshot(identities, PackedInt64Array([
		tick, int(context["now_ms"]), config.mtu, oldest_pending, workers,
		GSNetIdentity.Authority.SHARED, config.native_reads, 1 if _core_reads_positions(core) else 0,
		config.snapshot_part_cap(),
	]))
	_ph_begin_usec += Time.get_ticks_usec() - begin_at
	var jobs: Array[SnapshotJob] = []
	var interest_started := Time.get_ticks_usec()
	if core_interest:
		# The library works out each peer's candidates itself, in its build threads.
		for peer_id in _peers:
			if phase >= 0 and posmod(peer_id, period) != phase:
				continue
			budget.begin_tick(peer_id)
			var job := SnapshotJob.new()
			job.peer_id = peer_id
			job.observer = _observer_for(peer_id)
			if _input_buffers.has(peer_id):
				job.lead = (_input_buffers[peer_id] as GSNetInput.Buffer).take_lead_sample()
			job.send_lead = job.lead.x != GSNetInput.Buffer.LEAD_NONE \
				and messages.peer_supports(peer_id, GSNetMessageRegistry.FEATURE_INPUT_LEAD)
			job.compact = messages.peer_supports(peer_id, GSNetMessageRegistry.FEATURE_UNCHANGED_RUNS)
			job.acked_tick = int(_acks.get(peer_id, 0))
			job.acked_ring = acked_ring(peer_id)
			job.strict = bool(_ack_wired.get(peer_id, false))
			job.remaining_bytes = budget.remaining(peer_id)
			# Not for_peer: the core keeps this budget between snapshots (see _submit_native).
			job.peer_budget = budget.record(peer_id)
			jobs.append(job)
	elif workers > 0 and send_fn.is_valid():
		for peer_id in _peers:
			if phase >= 0 and posmod(peer_id, period) != phase:
				continue
			budget.begin_tick(peer_id)
			jobs.append(_freeze_job(peer_id, tick))
		if not jobs.is_empty():
			var chunks := mini(workers, jobs.size())
			var cap := config.entity_cap()
			var interest_task := func(chunk: int) -> Array:
				return _interest_chunk(jobs, chunk, chunks, identities, context, cap)
			GSParallel.run(interest_task, chunks, &"net.snapshot", workers)
	else:
		for peer_id in _peers:
			if phase >= 0 and posmod(peer_id, period) != phase:
				continue
			budget.begin_tick(peer_id)
			var observer := _observer_for(peer_id)
			var relevant := interest.relevant_for(observer, identities, peer_id, context)
			if interest.thins():
				var kept: Array[GSNetIdentity] = []
				interest.thin_into(kept, observer, relevant, peer_id, context)
				relevant = kept
			var scores := interest.scores_for(observer, relevant, context)
			relevant = interest.prioritise(
				observer, relevant, config.entity_cap(), context, peer_id, scores
			)
			relevant = budget.accumulate(peer_id, relevant, scores)
			if config.peer_send_budget > 0 and relevant.size() > config.peer_send_budget:
				var kept: Array[GSNetIdentity] = []
				_within_send_budget(kept, relevant, observer)
				relevant = kept
			if not send_fn.is_valid():
				continue
			var job := SnapshotJob.new()
			job.peer_id = peer_id
			if _input_buffers.has(peer_id):
				job.lead = (_input_buffers[peer_id] as GSNetInput.Buffer).take_lead_sample()
			job.send_lead = job.lead.x != GSNetInput.Buffer.LEAD_NONE \
				and messages.peer_supports(peer_id, GSNetMessageRegistry.FEATURE_INPUT_LEAD)
			job.compact = messages.peer_supports(peer_id, GSNetMessageRegistry.FEATURE_UNCHANGED_RUNS)
			job.acked_tick = int(_acks.get(peer_id, 0))
			job.acked_ring = acked_ring(peer_id)
			job.strict = bool(_ack_wired.get(peer_id, false))
			job.remaining_bytes = budget.remaining(peer_id)
			job.peer_budget = budget.for_peer(peer_id)
			job.ordered = relevant
			jobs.append(job)

	var submit_started := Time.get_ticks_usec()
	_snapshot_interest_usec_total += submit_started - interest_started
	_submit_native_all(core, jobs, core_interest)
	var started := Time.get_ticks_usec()
	_snapshot_submit_usec_total += started - submit_started
	var applied := 0
	var apply_usec := 0
	_snapshot_join_usec = 0
	if workers > 0 and core.has_method(&"take_ready"):
		# Each peer is sent as soon as it and every peer before it are built, so the sends overlap
		# the later peers' builds; the order and the bytes are those of the one-batch path below.
		while applied < jobs.size():
			var ready: Array = core.take_ready()
			var got_at := Time.get_ticks_usec()
			_snapshot_join_usec += got_at - started
			if ready.is_empty():
				break
			for r: Array in ready:
				_apply_native_result(jobs[applied], r, core_interest, context)
				applied += 1
			started = Time.get_ticks_usec()
			apply_usec += started - got_at
	# Closes the snapshot: every result take_ready did not hand back (all of them without workers).
	var rest: Array = core.finish_snapshot()
	var applying := Time.get_ticks_usec()
	_snapshot_join_usec += applying - started
	_snapshot_join_usec_total += _snapshot_join_usec
	for r: Array in rest:
		_apply_native_result(jobs[applied], r, core_interest, context)
		applied += 1
	_snapshot_apply_usec_total += apply_usec + Time.get_ticks_usec() - applying
	return applied


## Queues every peer's build in the native core, in [param jobs]' order: in one
## [code]submit_peers_interest[/code] call when the core interest runs, [member GSNetConfig.native_submit_batch]
## is on and the core has it; otherwise one call per peer. The same jobs either way, so the same bytes.
func _submit_native_all(core: Object, jobs: Array[SnapshotJob], core_interest: bool) -> void:
	if not (core_interest and GSNetConfig.native_submit_batch and core.has_method(&"submit_peers_interest")):  # perf-lint: allow dynamic_call once a snapshot tick; an older native core lacks the batch call
		for job in jobs:
			_submit_native(core, job, core_interest)
		return
	var observers: Array = []  # perf-lint: allow all once a snapshot tick; the native core takes plain VarArrays (a typed array fails the call)
	var accumulators: Array = []  # perf-lint: allow all once a snapshot tick; plain VarArray for the native core
	var starved: Array = []  # perf-lint: allow all once a snapshot tick; plain VarArray for the native core
	var infos := PackedInt64Array()  # perf-lint: allow alloc once a snapshot tick, handed to the native core
	for job in jobs:
		var info := _interest_info(core, job)
		infos.append(info.size())
		infos.append_array(info)
		observers.append(job.observer)
		accumulators.append(job.peer_budget.accumulators)
		starved.append(job.peer_budget.starved_ticks)
	var queued: int = core.submit_peers_interest(observers, infos, accumulators, starved)  # perf-lint: allow dynamic_call the core is a native object the game makes; one call a snapshot tick
	if queued != jobs.size():
		GSLog.error(CHANNEL, "the native core queued fewer peers than submitted", {  # perf-lint: allow alloc error path only
			"queued": queued, "peers": jobs.size()})


## One peer's [code]submit_peer_interest[/code] info. The core keeps the budget from one snapshot to the
## next and loads it from the two dictionaries only when it does not hold it already; for_peer writes it back.
func _interest_info(core: Object, job: SnapshotJob) -> PackedInt64Array:
	var info := _native_info(job)
	var peer_budget := job.peer_budget
	var fresh := peer_budget._native != core
	if fresh and peer_budget._native != null:
		budget.for_peer(job.peer_id)
	peer_budget._native = core
	info.append(1 if fresh else 0)
	_append_ring(info, job.acked_ring)
	return info


func _native_info(job: SnapshotJob) -> PackedInt64Array:
	return PackedInt64Array([  # perf-lint: allow alloc the native core keeps no per-peer info buffer; one small array a peer a snapshot
		job.peer_id, job.acked_tick, 1 if job.strict else 0, 1 if job.compact else 0,
		job.remaining_bytes, 1 if job.send_lead else 0, job.lead.x, job.lead.y,
	])


## Queues one peer's build in the native core (built at once without workers).
func _submit_native(core: Object, job: SnapshotJob, core_interest: bool) -> void:
	if core_interest:
		var peer_budget := job.peer_budget
		core.submit_peer_interest(job.observer, _interest_info(core, job),
			peer_budget.accumulators, peer_budget.starved_ticks)
	else:
		var info := _native_info(job)
		_append_ring(info, job.acked_ring)
		core.submit_peer(job.ordered, info,
			job.peer_budget.accumulators, job.peer_budget.starved_ticks)


## Sends one peer's native build result and records it, as [method _send_snapshots_native] gets them.
func _apply_native_result(job: SnapshotJob, r: Array, core_interest: bool, context: Dictionary) -> void:
	var peer_id := job.peer_id
	var peer_budget := job.peer_budget
	if core_interest:
		interest.note_cap(peer_id, int(r[11]), config.entity_cap(), context)
	elif not job.answer.is_empty():
		interest.commit_relevance(peer_id, job.answer)
		interest.note_cap(peer_id, job.cap_count, config.entity_cap(), context)
	peer_budget.starved_this_tick += int(r[3])
	peer_budget.total_starved += int(r[3])
	peer_budget.bytes_this_second += int(r[4])
	if bool(r[5]):
		snapshots_split += 1
	unchanged_listed += int(r[6])
	unchanged_bytes_saved += int(r[7])
	input_leads_sent += int(r[8])
	if not _warned_oversize and int(r[9]) >= 0:
		_warned_oversize = true
		var big := registry.get_identity(int(r[9]))
		GSLog.warn(CHANNEL, "an entity's state alone is bigger than the snapshot MTU; it is sent oversized", {
			"net_id": int(r[9]), "prefab": str(big.prefab_id) if big != null else "",
			"bytes": int(r[10]), "mtu": config.mtu,
		})
	var payloads: Array = r[1]
	var counts: PackedInt32Array = r[2]
	for index in payloads.size():
		var payload: PackedByteArray = payloads[index]
		send_fn.call(peer_id, payload, GSNetMessage.Delivery.UNRELIABLE)  # perf-lint: allow dynamic_call the transport is a Callable the game supplies
		largest_part_bytes = maxi(largest_part_bytes, payload.size())
		budget.note_packet(peer_id, payload.size())
		stats.note_sent(payload.size(), counts[index])
		GSNetCostProbe.note(&"snapshot", GSNetCostProbe.OUT, payload.size())


## Snapshots for every peer on this phase, built on [param workers] threads and sent from here in
## peer order. Each task writes its own peers' records in place (shared-table inserts are made first);
## one task per worker, never per peer, so each owns a run of peers and shares its [GSNetBehaviour.EncodeCache].
func _send_snapshots_pooled(
	tick: int, identities: Array[GSNetIdentity], phase: int, period: int,
	context: Dictionary, workers: int
) -> int:
	var prep_started := Time.get_ticks_usec()
	var jobs: Array[SnapshotJob] = []
	for peer_id in _peers:
		if phase >= 0 and posmod(peer_id, period) != phase:
			continue
		budget.begin_tick(peer_id)
		jobs.append(_freeze_job(peer_id, tick))

	if jobs.is_empty():
		return 0

	var chunks := mini(workers, jobs.size())
	var cap := config.entity_cap()

	# Interest first, on the workers, so a view is made only for what a peer is sent (as the
	# inline path does) and not for every entity of every peer.
	var interest_task := func(chunk: int) -> Array:
		return _interest_chunk(jobs, chunk, chunks, identities, context, cap)
	GSParallel.run(interest_task, chunks, &"net.snapshot", workers)
	for job in jobs:
		for identity: GSNetIdentity in job.ordered:
			for behaviour in identity.behaviours:
				var _view := behaviour.view_for(job.peer_id)

	var task := func(chunk: int) -> Array:
		return _build_chunk(jobs, chunk, chunks, tick)

	var started := Time.get_ticks_usec()
	_snapshot_prep_usec_total += started - prep_started
	var results := GSParallel.run(task, chunks, &"net.snapshot", workers)
	_snapshot_join_usec = Time.get_ticks_usec() - started
	_snapshot_join_usec_total += _snapshot_join_usec
	_snapshot_pooled += 1
	_snapshot_pooled_peers = jobs.size()
	_snapshot_pooled_workers = chunks

	var sent_to := 0
	var applying := Time.get_ticks_usec()
	for builds: Array in results:
		for build: SnapshotBuild in builds:
			_apply_build(build, context)
			sent_to += 1
	_snapshot_apply_usec_total += Time.get_ticks_usec() - applying
	return sent_to


## Relevance, ranking and the budget's accumulation for peers [code][chunk * n / chunks,
## (chunk + 1) * n / chunks)[/code] of [param jobs], stored on each job. Runs on a worker:
## reads the frozen world and writes only the job and its peer's budget record.
func _interest_chunk(
	jobs: Array[SnapshotJob], chunk: int, chunks: int, identities: Array[GSNetIdentity],
	context: Dictionary, cap: int
) -> Array:
	var from := chunk * jobs.size() / chunks
	var to := (chunk + 1) * jobs.size() / chunks
	for j in range(from, to):
		var job := jobs[j]
		var answer := interest.relevance(job.observer, identities, job.peer_id, context)
		var relevant: Array = answer[0]
		if interest.thins():
			var kept: Array = []
			interest.thin_into(kept, job.observer, relevant, job.peer_id, context)
			relevant = kept

		var scores := interest.scores_for(job.observer, relevant, context)

		job.cap_count = relevant.size()
		relevant = interest.ranked(job.observer, relevant, cap, context, scores)
		if _test_skew_pooled:
			job.acked_tick = 0
		job.ordered = budget.accumulate_record(job.peer_budget, relevant, scores)
		if config.peer_send_budget > 0 and job.ordered.size() > config.peer_send_budget:
			var kept: Array = []
			_within_send_budget(kept, job.ordered, job.observer)
			job.ordered = kept
		job.answer = answer
	return []


## The first [member GSNetConfig.peer_send_budget] of [param ordered] (accumulator order) into
## [param out], and every later one [param observer]'s owner owns. Those left out keep their
## accumulated priority and lead a later snapshot. Reads fields only, so a worker may run it.
func _within_send_budget(out: Array, ordered: Array, observer: GSNetIdentity) -> void:
	var limit := config.peer_send_budget
	var owner := observer.owner_peer_id if observer != null else -1
	for i in ordered.size():
		var identity: GSNetIdentity = ordered[i]
		if i < limit or (owner > 0 and identity.owner_peer_id == owner):
			out.append(identity)


## Builds the snapshots of peers [code][chunk * n / chunks, (chunk + 1) * n / chunks)[/code]
## of [param jobs] from what [method _interest_chunk] stored. Runs on a worker: reads the
## frozen world, and writes only what it creates and its own peers' records.
func _build_chunk(jobs: Array[SnapshotJob], chunk: int, chunks: int, tick: int) -> Array:
	var out: Array = []
	var from := chunk * jobs.size() / chunks
	var to := (chunk + 1) * jobs.size() / chunks
	var caches := {}
	for j in range(from, to):
		var job := jobs[j]
		var build := _build_peer(job, tick, job.ordered, caches)
		build.relevance = job.answer
		build.cap_count = job.cap_count
		out.append(build)
	return out


## The acked ring in native submit info (ABI 4): its size, then its ticks.
static func _append_ring(info: PackedInt64Array, ring: PackedInt64Array) -> void:
	info.append(ring.size())
	info.append_array(ring)
