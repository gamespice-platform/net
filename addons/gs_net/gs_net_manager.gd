@tool
class_name GSNetManager
extends "gs_net_manager_ack.gd"

## Drives the netcode. One per network session; place it and it runs.
##
## Owns the tick loop and wires the pieces together (clock, registry, spawner, interest, budget, interpolator, predictor, history), each reachable and replaceable. Sends through [member send_fn], so it is transport-agnostic. Usage: README.md.

func _ready() -> void:
	if Engine.is_editor_hint():
		return
	GSRegistry.register(_service_name(), self)


func _exit_tree() -> void:
	GSRegistry.unregister_instance(_service_name(), self)


func _service_name() -> StringName:
	return GSRegistry.scoped_name(SERVICE, service_scope)


## Prepares everything. Call before [method start], or let [method start] call it.
func setup() -> GSResult:
	if config == null:
		config = GSNetConfig.new()

	if config_file != "":
		var loaded := config.apply_json_file(config_file)
		if not loaded.ok:
			return loaded

	config.apply_env()
	config.apply_cli()

	var valid := config.validate()
	if not valid.ok:
		return valid

	clock = GSNetClock.new(config.tick_rate, is_server)
	clock.input_margin_ticks = config.input_margin_ticks
	clock.adaptive_margin = config.adaptive_input_margin
	clock.lead_slack_ticks = config.input_lead_slack_ticks

	registry = GSNetRegistry.new(is_server, local_peer_id)
	messages = GSNetMessageRegistry.new()
	messages.peer_refused.connect(_on_peer_refused)
	budget = GSNetBudget.new(config)
	stats = GSNetStats.new()

	if interest == null:
		var distance := GSNetInterestDistance.new()
		distance.radius = config.interest_radius
		distance.far_every = config.far_every
		distance.far_distance = config.far_distance
		interest = distance
	elif interest is GSNetInterestGrid:
		# The config's knob, documented since the first version and applied by
		# nothing: a host that assigned a grid got the grid's own default whatever
		# the config said.
		(interest as GSNetInterestGrid).cell_size = config.interest_cell_size

	if is_server:
		history = GSNetHistory.new(config)
		_message_limiter = GSRateLimiter.new(
			float(config.client_message_rate),
			float(config.client_message_rate)
		)
	else:
		interpolator = GSNetInterpolator.new(config)
		predictor = GSNetPredictor.new(config)
		_local_inputs = GSNetInput.Buffer.new(config.input_history_ticks)

	_resolve_spawner()

	GSLog.info(
		CHANNEL,
		"netcode ready",
		{
			"role": "server" if is_server else "client",
			"tick_rate": config.tick_rate,
			"snapshot_rate": config.snapshot_rate,
			"interest": interest.strategy_name,
		}
	)

	return GSResult.success(self)


func _resolve_spawner() -> void:
	if spawner_ref == null:
		spawner_ref = GSNodeRef.of_created(&"Spawner", GSNetSpawner)

	var resolved := spawner_ref.resolve(self)

	if resolved.ok:
		spawner = resolved.value as GSNetSpawner
	else:
		GSLog.warn(
			CHANNEL, "could not resolve a spawner; creating one",
			{"ref": spawner_ref.describe()}
		)
		spawner = GSNetSpawner.new()
		spawner.name = "Spawner"
		add_child(spawner)

	spawner.setup(registry, config)
	spawner.spawned.connect(func(identity: GSNetIdentity) -> void:
		entity_spawned.emit(identity))
	spawner.despawned.connect(func(net_id: int) -> void:
		_forget_entity(net_id)
		entity_despawned.emit(net_id))


## Starts ticking.
func start() -> GSResult:
	if _running:
		return GSResult.success(self)

	if clock == null:
		var prepared := setup()
		if not prepared.ok:
			return prepared

	messages.seal()
	_running = true

	GSLog.info(
		CHANNEL, "started", {"schema": messages.schema_hash().substr(0, 12)}
	)

	# A client announces its schema first: the server decides compatibility, so a refusal
	# must arrive before anything else the join sends.
	if not is_server:
		announce_schema(1)
	for peer_id in _peers:
		announce_schema(peer_id)

	return GSResult.success(self)


## Sends this end's message schema to a peer, through [member send_fn]. See [method GSNetMessageRegistry.schema_payload].
##
## Automatic in [method add_peer] and [method start], over RELIABLE; call again once a late reliable route exists. Adopting twice is harmless. Decoding never waits for the table (wire ids derive from names); only the REQUIRED-type check does.
func announce_schema(peer_id: int) -> bool:
	if not send_fn.is_valid() or messages == null:
		return false

	var payload := messages.schema_payload()
	send_fn.call(peer_id, payload, GSNetMessage.Delivery.RELIABLE)  # perf-lint: allow dynamic_call the transport is a Callable the game supplies
	stats.note_sent(payload.size(), 1)
	GSNetCostProbe.note(&"schema", GSNetCostProbe.OUT, payload.size())
	return true


func _on_peer_refused(peer_id: int, error: GSError) -> void:
	GSLog.warn(CHANNEL, "peer cannot play with this schema", {
		"peer": peer_id, "why": error.message, "detail": error.detail,
	})
	peer_schema_refused.emit(peer_id, error)


func stop() -> void:
	_running = false
	_peers.clear()
	_input_buffers.clear()
	_acks.clear()
	_acked_rings.clear()
	_ack_wired.clear()
	_ledger_off()
	_peer_added_tick.clear()
	_starved_ticks.clear()
	_last_inputs.clear()
	_snapshot_heard_tick = -1
	_last_snapshot_tick = 0
	_applied_snapshot_tick = 0
	_receiving_tick = -1
	_receiving_mask = 0
	_receiving_total = 0
	_seen_ticks.clear()
	_pending_reconcile.clear()
	_replay_due_usec = 0

	if registry != null:
		registry.clear()
	if interpolator != null:
		interpolator.clear()
	if predictor != null:
		predictor.clear()
	if history != null:
		history.clear()

	GSLog.info(CHANNEL, "stopped")


## Registers a connected peer. Server side.
func add_peer(peer_id: int) -> void:
	if _peers.has(peer_id):
		return

	_peers.append(peer_id)
	_input_buffers[peer_id] = GSNetInput.Buffer.new(config.input_history_ticks)
	_acks[peer_id] = 0
	_acked_rings.erase(peer_id)
	_ack_wired[peer_id] = false
	_ledger_drop(peer_id)
	_peer_added_tick[peer_id] = _last_snapshot_tick
	_starved_ticks[peer_id] = 0

	GSLog.debug(CHANNEL, "peer added", {"peer": peer_id})

	if _running:
		announce_schema(peer_id)


## Removes a peer and everything it owned.
func remove_peer(peer_id: int) -> Array[GSNetIdentity]:
	_peers.erase(peer_id)
	_input_buffers.erase(peer_id)
	_acks.erase(peer_id)
	_acked_rings.erase(peer_id)
	_ack_wired.erase(peer_id)
	_peer_added_tick.erase(peer_id)
	_starved_ticks.erase(peer_id)
	_last_inputs.erase(peer_id)
	# Peer ids are reused: the next holder must not inherit this one's spent allowance.
	if _message_limiter != null:
		_message_limiter.reset(peer_id)

	if messages != null:
		messages.forget_peer(peer_id)

	budget.forget_peer(peer_id)
	interest.forget_peer(peer_id)
	if _native != null:
		_native.forget_peer(peer_id)

	# Every behaviour that ever replicated to this peer holds a record of what it was believed
	# to have; nothing else clears it, so a server churning players would leak one per behaviour.
	for identity in registry.all():
		for behaviour in identity.behaviours:
			behaviour.forget_peer(peer_id)

	var released := registry.take_owned_by(peer_id)

	GSLog.debug(
		CHANNEL, "peer removed", {"peer": peer_id, "entities": released.size()}
	)

	return released


func peers() -> Array[int]:
	return _peers.duplicate()


func input_buffer_for(peer_id: int) -> GSNetInput.Buffer:
	if not _input_buffers.has(peer_id):
		_input_buffers[peer_id] = GSNetInput.Buffer.new(config.input_history_ticks)
	return _input_buffers[peer_id]


func local_inputs() -> GSNetInput.Buffer:
	return _local_inputs


## Running totals of what a client spends on the network side of a frame, in wall-clock microseconds, for a readout or a benchmark to difference between two reads.
##
## [code]snapshot_usec[/code], [code]reconcile_usec[/code], [code]replayed_ticks[/code] (grows with latency), [code]predict_usec[/code], [code]client_ticks[/code].
func perf_counters() -> Dictionary:
	return {
		&"snapshots": _perf_snapshots,
		&"snapshot_usec": _perf_snapshot_usec,
		&"reconciles": _perf_reconciles,
		&"reconcile_usec": _perf_reconcile_usec,
		&"replayed_ticks": _perf_replayed_ticks,
		# Reconciles that found the prediction already right and replayed nothing
		# (GSNetConfig.skip_matching_replays); counted in `reconciles` too.
		&"skipped": predictor.skipped() if predictor != null else 0,
		&"client_ticks": _perf_client_ticks,
		&"predict_usec": _perf_predict_usec,
		# How far the prediction runs ahead of the newest snapshot: what each replay re-runs.
		&"lead_ticks": clock.input_tick() - clock.received_tick() if clock != null else 0,
		# Server side: ticks run, time simulating them (the game's tick runs inside a
		# behaviour's _net_simulate), and time recording history and sending snapshots.
		&"server_ticks": _perf_server_ticks,
		&"server_sim_usec": _perf_server_sim_usec,
		&"server_send_usec": _perf_server_send_usec,
		# Sections of server_tick: input taken and applied (before server_sim_usec), the
		# still-registered check (inside server_sim_usec), the rewind history record (inside server_send_usec).
		&"server_input_usec": _perf_server_input_usec,
		&"server_check_usec": _perf_server_check_usec,
		&"server_history_usec": _perf_server_history_usec,
		# Inside server_send_usec: freeze + interest prepare, and thaw.
		&"snap_prepare_usec": _ph_prepare_usec,
		&"snap_thaw_usec": _ph_thaw_usec,
		&"snap_snapshots": _ph_snapshots,
		# Also inside it: the core's begin (property reads), peer interest and ranking, handing the lists over,
		# the fork-to-join build, and sending what came back.
		&"snap_begin_usec": _ph_begin_usec,
		&"snap_nint_usec": _snapshot_interest_usec_total,
		&"snap_submit_usec": _snapshot_submit_usec_total,
		&"snap_join_usec": _snapshot_join_usec_total,
		&"snap_apply_usec": _snapshot_apply_usec_total,
	}


func describe() -> Dictionary:
	var d := {
		"role": "server" if is_server else "client",
		"running": _running,
		"peers": _peers.size(),
		"entities": registry.count() if registry != null else 0,
		"clock": clock.describe() if clock != null else {},
		"stats": stats.describe() if stats != null else {},
		"interest": interest.describe() if interest != null else {},
	}

	if not is_server:
		d["held_ticks"] = _held_ticks

	if is_server:
		d["snapshots_split"] = snapshots_split
		d["largest_part_bytes"] = largest_part_bytes
		d["mtu"] = config.mtu if config != null else 0
		d["unchanged_listed"] = unchanged_listed
		d["unchanged_bytes_saved"] = unchanged_bytes_saved
		d["input_leads_sent"] = input_leads_sent
		d["snapshot_threads"] = {
			"configured": config.snapshot_workers if config != null else 0,
			"mean_join_usec": _snapshot_join_usec_total / maxi(1, _ph_snapshots),
			"mean_apply_usec": _snapshot_apply_usec_total / maxi(1, _ph_snapshots),
		}

	if interpolator != null:
		d["interpolation"] = interpolator.describe()
	if predictor != null:
		d["prediction"] = predictor.describe()
		if config != null and config.reconcile_once_per_frame:
			d["prediction"]["coalesced"] = _reconciles_coalesced
			d["prediction"]["flushes_held"] = _flushes_held
	if history != null:
		d["lag_compensation"] = history.describe()

	return d


## Lines for a `net_status` console command.
func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()

	out.append("role       %s" % ("server" if is_server else "client"))
	out.append("entities   %d" % (registry.count() if registry != null else 0))

	if clock != null:
		out.append("tick       %d (%s)" % [
			clock.tick, "synced" if clock.is_synced() else "SYNCING"
		])
		out.append("rtt        %d ms, jitter %d ms" % [
			int(clock.rtt_ms()), int(clock.jitter_ms())
		])
		if not is_server:
			out.append("lead       %s" % clock.describe_lead())

	if is_server and config != null:
		out.append("snapshots  %d split, largest part %d B of %d" % [
			snapshots_split, largest_part_bytes, config.mtu
		])
		out.append("unchanged  %d listed, %d B of headers saved" % [
			unchanged_listed, unchanged_bytes_saved
		])
		out.append("leads      %d sent to clients" % input_leads_sent)
		if _native_note != "":
			out.append("native     %s" % _native_note)
		if config.snapshot_workers != 0:
			var n := maxi(1, _ph_snapshots)
			out.append("threads    %d asked; mean us: join %d, apply %d" % [
				config.snapshot_workers, _snapshot_join_usec_total / n, _snapshot_apply_usec_total / n,
			])
			for line in GSParallel.describe_lines():
				out.append("  " + line)

	if stats != null:
		out.append("")
		out.append_array(stats.describe_lines())

	if interpolator != null:
		out.append("")
		out.append("interpolation:")
		var interp := interpolator.describe()
		for key in interp:
			out.append("  %-18s %s" % [str(key), str(interp[key])])

	if predictor != null:
		out.append("")
		out.append("prediction:")
		var pred := predictor.describe()
		for key in pred:
			out.append("  %-18s %s" % [str(key), str(pred[key])])

	if budget != null and is_server:
		out.append("")
		out.append_array(budget.describe_lines())

	return out

