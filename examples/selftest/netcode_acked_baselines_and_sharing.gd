extends "netcode_render_delay_and_prediction.gd"

## Sections of netcode_demo.gd.














## A stop whose snapshot is lost is not rewound to a stale position.
func _check_standing_still_lossy(per_tick: float) -> void:
	# Moving, then stopped by the server, and the snapshot carrying the stop is lost. The next has
	# nothing new against what the server BELIEVES the client has, so without re-sending until
	# confirmed the client rewinds to a stale position, read as the server's word.
	var stopped := _standing_still_run(false, true, STILL_STOP_AT)
	var lossy_bound := float(STILL_LEAD + 2 * STILL_INTERVAL) * per_tick + 0.01
	_check(
		"lossy: stopped by the server, and pulled back (worst %.2f m, bound %.2f)"
			% [float(stopped["worst"]), lossy_bound],
		float(stopped["worst"]) <= lossy_bound
	)
	_check(
		"lossy: the snapshot carrying the stop was the one lost",
		bool(stopped["stop_lost"])
	)
	_check(
		"lossy: and no rewind was to a stale position (%d of %d)"
			% [int(stopped["stale"]), int(stopped["snapshots"])],
		int(stopped["stale"]) == 0
	)


## A server that holds a predicted entity still while a client predicts it moving: the snapshot
## carries the entity with nothing in it (no input reaches the server, as for a server-only
## freeze), and the client must read that as "your last-sent state" and be pulled back. [param lossy] drops one snapshot in four, acknowledgements wired.
func _test_standing_still() -> void:
	print("")
	print("[a predicted entity the server holds still]")

	# The client may be ahead of the server by its input lead plus the snapshot interval
	# since the last one it applied — plus one more interval for every snapshot lost —
	# at 10 m/s and 60 Hz. Anything beyond that is a prediction nothing corrected.
	var per_tick := 10.0 / 60.0

	var held := _standing_still_run(false, false, 0)
	var held_bound := float(STILL_LEAD + STILL_INTERVAL) * per_tick + 0.01
	_check(
		"the client is pulled back (worst %.2f m, bound %.2f)" % [float(held["worst"]), held_bound],
		float(held["worst"]) <= held_bound
	)
	_check(
		"and every snapshot reconciled it (%d of %d)"
			% [int(held["replays"]), int(held["snapshots"])],
		int(held["replays"]) == int(held["snapshots"]) and int(held["snapshots"]) > 0
	)
	_check(
		"to where the server holds it, every time (%d wrong)" % int(held["stale"]),
		int(held["stale"]) == 0
	)

	# Bandwidth. The fix must not have bought this by sending the entity in full every
	# snapshot: held still, the owner's entity costs its header and nothing else.
	_check(
		"an entity held still costs its header, not its state (%d B/snapshot)"
			% int(held["tail_bytes"]),
		int(held["tail_bytes"]) <= 12
	)

	_check_standing_still_lossy(per_tick)

	# The control. The same harness with the server taking every input must agree, or the
	# harness is what disagrees and the checks above measure nothing.
	var moving := _standing_still_run(true, false, 0)
	_check(
		"control: a server that moves it agrees with the client (worst %.3f m)"
			% float(moving["worst"]),
		float(moving["worst"]) < 0.05
	)

	# The same hold, with the server listing the entity as unchanged rather than writing an empty
	# body. The client must still reconcile on every snapshot, where inputs are acknowledged and
	# the hold is enforced (#17).
	var listed := _standing_still_run(false, false, 0, true)
	_check(
		"listed as unchanged: pulled back all the same (worst %.2f m)" % float(listed["worst"]),
		float(listed["worst"]) <= held_bound
	)
	_check(
		"listed: every snapshot still reconciles it (%d of %d)"
			% [int(listed["replays"]), int(listed["snapshots"])],
		int(listed["replays"]) == int(listed["snapshots"]) and int(listed["snapshots"]) > 0
			and int(listed["stale"]) == 0
	)
	_check(
		"listed: and held still it costs less than its header (%d B, was %d)"
			% [int(listed["tail_bytes"]), int(held["tail_bytes"])],
		int(listed["tail_bytes"]) < int(held["tail_bytes"])
	)



func _still_manager(node_name: String, as_server: bool, peer: int, scope: StringName) -> GSNetManager:
	var m := GSNetManager.new()
	m.name = node_name
	m.is_server = as_server
	m.service_scope = scope
	m.local_peer_id = peer
	m.auto_tick = false
	m.config_file = ""
	m.config = GSNetConfig.new()
	m.config.tick_rate = 60
	m.config.snapshot_rate = 60 / STILL_INTERVAL
	if not as_server:
		# The first snapshot anchors the clock at the server's tick plus this lead, and
		# reconciliation replays up to the clock's tick, so it has to be the harness's lead,
		# or the first replay stops a tick short and the control reads that as disagreement.
		m.config.input_margin_ticks = STILL_LEAD
	add_child(m)
	return m


## Worst and last gap (x, y) between where the client predicted and where the server was.
func _still_gaps(server_at: Dictionary, client_at: Dictionary) -> Vector2:
	var worst := 0.0
	var last := 0.0
	for tick: int in server_at:
		if not client_at.has(tick):
			continue
		var gap := (client_at[tick] as Vector3).distance_to(server_at[tick] as Vector3)
		worst = maxf(worst, gap)
		last = gap
	return Vector2(worst, last)


## The steady-state packet size, from the last quarter, when nothing has changed for a
## long time and there is nothing left in flight to resend.
func _still_tail_bytes(bytes: Array[int]) -> int:
	var tail_bytes := 0
	for b in bytes.slice(int(bytes.size() * 0.75)):
		tail_bytes = maxi(tail_bytes, b)
	return tail_bytes


func _free_still_managers(host: GSNetManager, guest: GSNetManager) -> void:
	host.stop()
	guest.stop()
	remove_child(host)
	remove_child(guest)
	host.free()
	guest.free()


## Hooks the host's send (snapshots recorded in [param rec], every fourth dropped when lossy) and,
## for a compact run, the guest's schema reply.
func _still_wire(host: GSNetManager, guest: GSNetManager, lossy: bool, compact: bool, rec: Dictionary) -> void:
	var wire: Array[Dictionary] = rec["wire"]
	var sent: Array = rec["sent"]
	var bytes: Array[int] = rec["bytes"]
	var lost_ticks: Array[int] = rec["lost"]
	var now: Array = rec["now"]
	host.send_fn = func(_peer: int, payload: PackedByteArray, d: int) -> void:
		# Snapshots only; see _test_render_delay.
		if d != GSNetMessage.Delivery.UNRELIABLE:
			return
		sent[0] += 1
		bytes.append(payload.size())
		if lossy and sent[0] % 4 == 0:
			lost_ticks.append(now[0])
			return
		wire.append({"payload": payload, "tick": now[0]})

	# The client's schema reaches the server only when asked for: it is what tells the server
	# this client reads unchanged lists (docs/wire.md#unchanged-entities). Without it the
	# runs below are the format every client before the lists reads.
	if compact:
		guest.send_fn = func(_peer: int, payload: PackedByteArray, d: int) -> void:
			if d != GSNetMessage.Delivery.UNRELIABLE:
				var _adopted: GSResult = host.receive(payload, 2)


## The player on the server and its remote on the guest; their Movement behaviours.
func _still_spawn(host: GSNetManager, guest: GSNetManager) -> Array:
	host.add_peer(2)
	host.spawner.register_factory(&"player", _build_player)
	guest.spawner.register_factory(&"player", _build_player)

	var on_server: GSNetIdentity = host.spawner.spawn(&"player", 2, Transform3D.IDENTITY, 0).value
	var on_client: GSNetIdentity = guest.spawner.spawn_remote(
		&"player", on_server.net_id, 2, Transform3D.IDENTITY, 0
	).value
	return [on_server.behaviours[0] as Movement, on_client.behaviours[0] as Movement]


## Delivers the recorded snapshots at client tick [param c]: how many applied, and how many left the
## rewound position away from what the server had at the tick they were built on.
func _still_deliver(guest: GSNetManager, movement: Movement, wire: Array[Dictionary], server_at: Dictionary, c: int) -> Vector2i:
	var applied_count := 0
	var stale := 0
	for entry in wire:
		guest.clock.tick = c
		var applied: GSResult = guest.receive_snapshot(entry["payload"] as PackedByteArray)
		if not applied.ok:
			continue
		applied_count += 1
		var rewound: Variant = movement.authoritative_values().get(&"position")
		var truth: Vector3 = server_at[int(entry["tick"])]
		if rewound == null or (rewound as Vector3).distance_to(truth) > 0.05:
			stale += 1
	return Vector2i(applied_count, stale)


## One run of [method _test_standing_still]. [param server_moves] gives the server the client's
## inputs (until non-zero [param stop_at], then it stops the entity itself); [param lossy] drops
## every fourth snapshot. Returns worst and final gap, and how many rewinds went to a wrong position.
func _standing_still_run(server_moves: bool, lossy: bool, stop_at: int, compact: bool = false) -> Dictionary:
	const TICKS := 120
	var scope := "still_%d_%d_%d_%d" % [int(server_moves), int(lossy), stop_at, int(compact)]

	var host := _still_manager("StillServer_" + scope, true, 1, StringName(scope + "_server"))
	var guest := _still_manager("StillClient_" + scope, false, 2, StringName(scope + "_client"))

	var _a := host.setup()
	var _b := guest.setup()

	# payload, and the server tick it was built on — so the rewind can be checked against
	# what the server really had at that tick.
	var wire: Array[Dictionary] = []
	var sent := [0]
	var bytes: Array[int] = []
	var lost_ticks: Array[int] = []
	var now := [0]
	_still_wire(host, guest, lossy, compact, {"wire": wire, "sent": sent, "bytes": bytes, "lost": lost_ticks, "now": now})

	var _c := host.start()
	var _d := guest.start()
	var moves := _still_spawn(host, guest)
	var server_movement: Movement = moves[0]
	var client_movement: Movement = moves[1]

	var server_at := {}
	var client_at := {}
	var snapshots := 0
	var stale := 0
	var replays_before := int(guest.predictor.describe()["replays"])

	for s in range(1, TICKS + 1):
		var c := s + STILL_LEAD
		now[0] = s

		# The client samples, records and predicts tick c.
		var input := DemoInput.new()
		input.tick = c
		input.delta = 1.0 / 60.0
		input.move = Vector2(1.0, 0.0)
		guest.local_inputs().push(input)
		client_movement.call(&"_net_apply_input", input, c)
		guest.predictor.predict(guest.registry.predicted(), c, 1.0 / 60.0)
		client_at[c] = client_movement.position

		# The server either takes it, or never hears of it, or stops the entity itself.
		var takes := server_moves or (stop_at > 0 and c < stop_at)
		if takes:
			var copy := DemoInput.new()
			copy.tick = c
			copy.delta = input.delta
			copy.move = input.move
			host.input_buffer_for(2).push(copy)

		if stop_at > 0 and s == stop_at:
			server_movement.current_input = null
			server_movement.velocity = Vector3.ZERO

		host.server_tick(s)
		server_at[s] = server_movement.position

		var heard := _still_deliver(guest, client_movement, wire, server_at, c)
		snapshots += heard.x
		stale += heard.y
		wire.clear()

		# The acknowledgement rides in front of the next input packet, as every game's does.
		var _ack: GSResult = host.receive_ack_payload(2, guest.encode_ack())

	var gaps := _still_gaps(server_at, client_at)
	var tail_bytes := _still_tail_bytes(bytes)

	var out := {
		"worst": gaps.x,
		"last": gaps.y,
		"snapshots": snapshots,
		"stale": stale,
		"stop_lost": lost_ticks.has(stop_at),
		"replays": int(guest.predictor.describe()["replays"]) - replays_before,
		"tail_bytes": tail_bytes,
	}

	_free_still_managers(host, guest)
	return out
