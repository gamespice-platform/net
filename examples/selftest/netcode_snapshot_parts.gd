extends "netcode_reconcile_and_snapshot_stagger.gd"

## Sections of netcode_demo.gd.


## A snapshot bigger than [member GSNetConfig.mtu] goes out in parts, each applying alone:
## ENet fragments an unreliable packet over its MTU and losing any fragment loses the packet.
## Every check below is armed (the setting was once declared and read by nothing).
func _test_snapshot_parts() -> void:
	print("")
	print("[snapshot parts]")

	const ENTITIES := 40
	const MTU := 256
	var host := _parts_manager("PartsServer", true, MTU)
	var watcher := _parts_manager("PartsClient", false, MTU)

	var sent: Array[PackedByteArray] = []
	host.send_fn = func(peer_id: int, payload: PackedByteArray, d: int) -> void:
		if peer_id != 2:
			return
		if d != GSNetMessage.Delivery.UNRELIABLE:
			var _schema: GSResult = watcher.receive(payload, 1)
			return
		sent.append(payload)

	host.start()
	watcher.start()
	host.add_peer(2)
	host.spawner.register_factory(&"player", _build_player)
	watcher.spawner.register_factory(&"player", _build_player)

	var on_server: Array[Movement] = []
	var on_client: Array[Movement] = []
	for i in ENTITIES:
		var spawned: GSResult = host.spawner.spawn(&"player", 3, Transform3D.IDENTITY, 0)
		var server_entity: GSNetIdentity = spawned.value
		var _mirror: GSResult = watcher.spawner.spawn_remote(&"player", server_entity.net_id, 3, Transform3D.IDENTITY, 0)
		on_server.append(server_entity.behaviours[0] as Movement)
		on_client.append(watcher.registry.get_identity(server_entity.net_id).behaviours[0] as Movement)

	var deliver := func(payload: PackedByteArray) -> void:
		var _r: GSResult = watcher.receive_snapshot(payload)
		var _a: GSResult = host.receive_ack_payload(2, watcher.encode_ack())

	var at := func(m: Movement) -> float:
		return float((m.received_values().get(&"position", Vector3.ZERO) as Vector3).x)
	var s := {"host": host, "watcher": watcher, "sent": sent, "on_server": on_server,
		"on_client": on_client, "deliver": deliver, "at": at}
	_parts_check_first_tick(s, ENTITIES, MTU)
	var second := _parts_check_lost_part(s, ENTITIES)
	_parts_check_late_and_resent(s, second, ENTITIES)
	_parts_check_older_after_newer(s, ENTITIES)
	_parts_check_under_mtu(s, ENTITIES)
	_parts_check_max_parts(s, MTU)

	host.stop()
	watcher.stop()
	remove_child(host)
	remove_child(watcher)
	host.free()
	watcher.free()


func _parts_check_first_tick(s: Dictionary, ENTITIES: int, MTU: int) -> void:
	var host: GSNetManager = s.host
	var watcher: GSNetManager = s.watcher
	var sent: Array[PackedByteArray] = s.sent
	var on_server: Array[Movement] = s.on_server
	var on_client: Array[Movement] = s.on_client
	var deliver: Callable = s.deliver
	var at: Callable = s.at
	for i in ENTITIES:
		on_server[i].position = Vector3(1.0 + i, 0, 0)
	host.server_tick(3)
	var first := sent.duplicate()
	sent.clear()

	var largest := 0
	var total_bytes := 0
	var total_entities := 0
	for payload in first:
		largest = maxi(largest, payload.size())
		total_bytes += payload.size()
		total_entities += _part_count(payload)
	_check("a snapshot over the MTU is sent in parts (%d)" % first.size(), first.size() > 1)
	_check("every part is within the MTU (largest %d of %d)" % [largest, MTU], largest <= MTU)
	_check("each entity is in one part (%d of %d)" % [total_entities, ENTITIES], total_entities == ENTITIES)
	_check("parts are full, not one entity each (%d B in %d)" % [total_bytes, first.size()],
		first.size() * MTU < total_bytes + MTU * 2)

	for payload in first:
		deliver.call(payload)
	var arrived := 0
	for i in ENTITIES:
		if absf(at.call(on_client[i]) - (1.0 + i)) < 0.02:
			arrived += 1
	_check("every part applies: all %d entities arrive (%d)" % [ENTITIES, arrived], arrived == ENTITIES)
	_check("the whole tick is acknowledged once every part is in (%d)" % watcher.ack_tick(),
		watcher.ack_tick() == 3)
	_check("a second part is not a repeated or late snapshot to the stats (%d)" % watcher.stats.out_of_order,
		watcher.stats.out_of_order == 0 and watcher.stats.snapshots_lost == 0)
	_check("and the decode is clean (%d)" % watcher.stats.decode_failures,
		watcher.stats.decode_failures == 0)


func _parts_check_lost_part(s: Dictionary, ENTITIES: int) -> Array[PackedByteArray]:
	var host: GSNetManager = s.host
	var watcher: GSNetManager = s.watcher
	var sent: Array[PackedByteArray] = s.sent
	var on_server: Array[Movement] = s.on_server
	var on_client: Array[Movement] = s.on_client
	var deliver: Callable = s.deliver
	var at: Callable = s.at
	for i in ENTITIES:
		on_server[i].position = Vector3(100.0 + i, 0, 0)
	host.server_tick(6)
	var second := sent.duplicate()
	sent.clear()
	var lost_count := _part_count(second[1]) if second.size() > 1 else -1
	for index in second.size():
		if index != 1:
			deliver.call(second[index])
	var moved := 0
	var stayed := 0
	for i in ENTITIES:
		var x: float = at.call(on_client[i])
		if absf(x - (100.0 + i)) < 0.02:
			moved += 1
		elif absf(x - (1.0 + i)) < 0.02:
			stayed += 1
	_check("with part 1 lost, the other parts' entities still arrive (%d moved)" % moved,
		moved == ENTITIES - lost_count)
	_check("only the lost part's entities are stale (%d of %d)" % [stayed, lost_count],
		lost_count > 0 and stayed == lost_count)
	_check("a tick with a part missing is not acknowledged (%d)" % watcher.ack_tick(),
		watcher.ack_tick() == 3)
	return second


func _parts_check_late_and_resent(s: Dictionary, second: Array[PackedByteArray], ENTITIES: int) -> void:
	var host: GSNetManager = s.host
	var watcher: GSNetManager = s.watcher
	var sent: Array[PackedByteArray] = s.sent
	var on_server: Array[Movement] = s.on_server
	var on_client: Array[Movement] = s.on_client
	var deliver: Callable = s.deliver
	var at: Callable = s.at
	# A late copy of the lost part, after a newer tick: superseded, not applied.
	on_server[0].position = Vector3(200.0, 0, 0)
	host.server_tick(9)
	for payload in sent:
		deliver.call(payload)
	sent.clear()
	_check("the next, complete tick is acknowledged (%d)" % watcher.ack_tick(), watcher.ack_tick() == 9)
	var current := func() -> int:
		var n := 0
		for i in range(1, ENTITIES):
			if absf(at.call(on_client[i]) - (100.0 + i)) < 0.02:
				n += 1
		return n
	var before_late: int = current.call()
	deliver.call(second[1])
	var after_late: int = current.call()
	_check("a late part of an older tick is superseded (%d, was %d)" % [after_late, before_late],
		after_late == before_late and before_late < ENTITIES - 1)

	# The acknowledgement of 9 resolves 6 as lost, so what part 1 carried goes again.
	host.server_tick(12)
	for payload in sent:
		deliver.call(payload)
	sent.clear()
	var caught_up := 0
	for i in range(1, ENTITIES):
		if absf(at.call(on_client[i]) - (100.0 + i)) < 0.02:
			caught_up += 1
	_check("the lost part's entities are re-sent and arrive (%d of %d)" % [caught_up, ENTITIES - 1],
		caught_up == ENTITIES - 1)


func _parts_check_older_after_newer(s: Dictionary, ENTITIES: int) -> void:
	var host: GSNetManager = s.host
	var sent: Array[PackedByteArray] = s.sent
	var on_server: Array[Movement] = s.on_server
	var on_client: Array[Movement] = s.on_client
	var deliver: Callable = s.deliver
	var at: Callable = s.at
	# A part of an older tick that turns up after a part of a newer, still incomplete one
	# is superseded too: entities are not in the same part every tick (the order is the
	# priority accumulator's), so it can carry an entity the newer part already moved.
	for i in ENTITIES:
		on_server[i].position = Vector3(400.0 + i, 0, 0)
	host.server_tick(13)
	var older := sent.duplicate()
	sent.clear()
	for i in ENTITIES:
		on_server[i].position = Vector3(500.0 + i, 0, 0)
	host.server_tick(14)
	var newer := sent.duplicate()
	sent.clear()
	deliver.call(newer[0])
	deliver.call(older[older.size() - 1])
	var went_back := 0
	for i in ENTITIES:
		if absf(at.call(on_client[i]) - (400.0 + i)) < 0.02:
			went_back += 1
	_check("an older part after a newer incomplete tick is not applied (%d)" % went_back,
		older.size() > 1 and newer.size() > 1 and went_back == 0)
	for index in range(1, newer.size()):
		deliver.call(newer[index])


func _parts_check_under_mtu(s: Dictionary, ENTITIES: int) -> void:
	var host: GSNetManager = s.host
	var watcher: GSNetManager = s.watcher
	var sent: Array[PackedByteArray] = s.sent
	var on_server: Array[Movement] = s.on_server
	var at: Callable = s.at
	host.config.mtu = 8192
	for i in ENTITIES:
		on_server[i].position = Vector3(300.0 + i, 0, 0)
	host.server_tick(15)
	_check("under the MTU a snapshot is one packet (%d)" % sent.size(), sent.size() == 1)
	if sent.size() == 1:
		var whole := sent[0]
		var reader := GSNetReader.new(whole)
		var _tick := reader.read_uint(32)
		var count := reader.read_uint(12)
		# Walk the entities with the client's own declarations, then look at what is left.
		var _applied: GSResult = watcher.receive_snapshot(whole)
		_check("and it carries no part trailer (%d entities, %d B)" % [count, whole.size()],
			count == ENTITIES and whole.size() * 8 - _bits_before_trailer(whole, watcher) < 8)
	sent.clear()


func _parts_check_max_parts(s: Dictionary, MTU: int) -> void:
	var host: GSNetManager = s.host
	var watcher: GSNetManager = s.watcher
	var sent: Array[PackedByteArray] = s.sent
	var deliver: Callable = s.deliver
	var at: Callable = s.at
	host.config.mtu = MTU
	host.config.max_entities_per_snapshot = 0
	for i in 200:
		var spawned: GSResult = host.spawner.spawn(&"player", 3, Transform3D.IDENTITY, 0)
		var extra: GSNetIdentity = spawned.value
		var _mirror: GSResult = watcher.spawner.spawn_remote(&"player", extra.net_id, 3, Transform3D.IDENTITY, 0)
	host.server_tick(18)
	var widest := 0
	for payload in sent:
		widest = maxi(widest, payload.size())
	_check("a snapshot is cut into at most %d parts (%d)" % [GSNetManager.MAX_SNAPSHOT_PARTS, sent.size()],
		sent.size() == GSNetManager.MAX_SNAPSHOT_PARTS and widest <= MTU)
	var failures_before := watcher.stats.decode_failures
	for payload in sent:
		deliver.call(payload)
	_check("and every one of them decodes", watcher.stats.decode_failures == failures_before)
	sent.clear()


## A thousand-entity world under the default entity cap reaches a client whole, within the parts limit.
func _test_snapshot_thousand() -> void:
	print("")
	print("[snapshot of a thousand entities]")

	const ENTITIES := 1000
	const OVERFLOW := 3000
	const MTU := 1200

	_check("the default per-snapshot cap covers a thousand entities (%d)" % GSNetConfig.new().entity_cap(),
		GSNetConfig.new().entity_cap() >= ENTITIES)

	var host := _parts_manager("ThousandServer", true, MTU)
	var watcher := _parts_manager("ThousandClient", false, MTU)
	var sent: Array[PackedByteArray] = []
	host.send_fn = func(peer_id: int, payload: PackedByteArray, d: int) -> void:
		if peer_id != 2:
			return
		if d != GSNetMessage.Delivery.UNRELIABLE:
			var _schema: GSResult = watcher.receive(payload, 1)
			return
		sent.append(payload)
	host.start()
	watcher.start()
	host.add_peer(2)
	host.spawner.register_factory(&"player", _build_player)
	watcher.spawner.register_factory(&"player", _build_player)

	var on_server: Array[Movement] = []
	var on_client: Array[Movement] = []
	_spawn_mirrored(host, watcher, ENTITIES, on_server, on_client)
	var largest := 0
	var first_parts := 0
	var arrived := 0
	var ticks := 0
	var tick := 3
	var run := _thousand_ticks(host, watcher, sent, on_client, ENTITIES, tick)
	largest = run["largest"]
	first_parts = run["first_parts"]
	arrived = run["arrived"]
	ticks = run["ticks"]
	tick = run["tick"]
	_check("a first snapshot of %d entities is %d parts, each within the MTU (largest %d)" % [ENTITIES, first_parts, largest],
		first_parts > 1 and first_parts <= GSNetManager.MAX_SNAPSHOT_PARTS and largest <= MTU)
	_check("what the sixteen parts could not hold follows within %d ticks: %d of %d arrived" % [ticks, arrived, ENTITIES],
		arrived == ENTITIES and ticks <= 3)
	_check("and the decode is clean (%d)" % watcher.stats.decode_failures, watcher.stats.decode_failures == 0)

	# More than sixteen parts hold: the rest waits for a later tick, nothing overflows or fails to decode.
	for i in range(ENTITIES, OVERFLOW):
		var spawned: GSResult = host.spawner.spawn(&"player", 3, Transform3D.IDENTITY, 0)
		var server_entity: GSNetIdentity = spawned.value
		var _mirror: GSResult = watcher.spawner.spawn_remote(&"player", server_entity.net_id, 3, Transform3D.IDENTITY, 0)
	host.server_tick(tick)
	var failures_before := watcher.stats.decode_failures
	for payload in sent:
		var _r: GSResult = watcher.receive_snapshot(payload)
	_check("a world too big for sixteen parts is cut at %d, still within the MTU, and decodes (%d)" % [sent.size(), watcher.stats.decode_failures],
		sent.size() <= GSNetManager.MAX_SNAPSHOT_PARTS and watcher.stats.decode_failures == failures_before)

	host.stop()
	watcher.stop()
	remove_child(host)
	remove_child(watcher)
	host.free()
	watcher.free()


## Spawns [param count] players on [param host], mirrored on [param watcher], each at x = 1 + index.
func _spawn_mirrored(host: GSNetManager, watcher: GSNetManager, count: int,
		on_server: Array[Movement], on_client: Array[Movement]) -> void:
	for i in count:
		var spawned: GSResult = host.spawner.spawn(&"player", 3, Transform3D.IDENTITY, 0)
		var server_entity: GSNetIdentity = spawned.value
		var _mirror: GSResult = watcher.spawner.spawn_remote(&"player", server_entity.net_id, 3, Transform3D.IDENTITY, 0)
		on_server.append(server_entity.behaviours[0] as Movement)
		on_client.append(watcher.registry.get_identity(server_entity.net_id).behaviours[0] as Movement)
		on_server[i].position = Vector3(1.0 + i, 0, 0)


## Ticks [param host] until every entity reached [param watcher] (at most 4 ticks); returns the counts.
func _thousand_ticks(host: GSNetManager, watcher: GSNetManager, sent: Array[PackedByteArray],
		on_client: Array[Movement], count: int, tick: int) -> Dictionary:
	var largest := 0
	var first_parts := 0
	var arrived := 0
	var ticks := 0
	while arrived < count and ticks < 4:
		host.server_tick(tick)
		tick += 1
		ticks += 1
		if ticks == 1:
			first_parts = sent.size()
		for payload in sent:
			largest = maxi(largest, payload.size())
			var _r: GSResult = watcher.receive_snapshot(payload)
			var _a: GSResult = host.receive_ack_payload(2, watcher.encode_ack())
		sent.clear()
		arrived = 0
		for i in count:
			if absf(float((on_client[i].received_values().get(&"position", Vector3.ZERO) as Vector3).x) - (1.0 + i)) < 0.02:
				arrived += 1
	return {"largest": largest, "first_parts": first_parts, "arrived": arrived, "ticks": ticks, "tick": tick}


## The extra scenarios of [method _test_snapshot_threads] against the base run [param off].
func _check_thread_variants(off: Dictionary, extra: Dictionary) -> void:
	_check("thin: far entities thinned change what is sent %s" % _first_difference(off["payloads"], (extra["thin"] as Array)[0]["payloads"]),
		_first_difference(off["payloads"], (extra["thin"] as Array)[0]["payloads"]) != "")
	for variant: String in extra:
		var runs: Array = extra[variant]
		var serial: Dictionary = runs[0]
		if variant == "thin":
			_check("thin: a pooled run sends the same payloads and state as the inline path",
				_first_difference(serial["payloads"], runs[1]["payloads"]) == ""
					and _first_difference(serial["states"], runs[1]["states"]) == "")
			continue
		_check("%s: the scenario sent snapshots under a held cache, linger and stagger (%d payloads)"
				% [variant, (serial["payloads"] as Array).size()], (serial["payloads"] as Array).size() > 100)
		var other: Dictionary = runs[1]
		_check("%s: three workers send the same payloads and state as the inline path (payloads: %s; state: %s)"
				% [variant, _first_difference(serial["payloads"], other["payloads"]), _first_difference(serial["states"], other["states"])],
			_first_difference(serial["payloads"], other["payloads"]) == ""
				and _first_difference(serial["states"], other["states"]) == "")


## A peer's first entity registered inside a tick, with workers on: the snapshot locates the
## observer but it was not in the frozen list, so interest must be asked about a frozen one.
## Fails (unfrozen asks) if the job takes the observer as it finds it.
func _test_first_entity_mid_tick() -> void:
	var host := _parts_manager("MidTick", true, 1200)
	host.config.snapshot_workers = 2
	var probe := FrozenProbe.new()
	probe.radius = 50.0
	probe.evaluation_interval_sec = 0.0
	host.interest = probe
	var sent := {}
	host.send_fn = func(peer_id: int, _payload: PackedByteArray, _d: int) -> void:
		sent[peer_id] = int(sent.get(peer_id, 0)) + 1
	host.start()
	host.spawner.register_factory(&"counted", _build_counted)
	var modern := host.messages.schema_payload()
	for peer in [2, 3]:
		host.add_peer(peer)
		var _adopted: GSResult = host.receive(modern, peer)
	var keep: Array = []
	for peer in [2, 3, 0, 0]:
		var identity: GSNetIdentity = host.spawner.spawn(&"counted", peer, Transform3D.IDENTITY, 0).value
		keep.append(identity)

	# The spawner is the one that spawns peer 3's... a third peer, joined with no entity.
	host.add_peer(4)
	var _adopted4: GSResult = host.receive(modern, 4)
	var spawner_identity := _make_entity(&"counted", 0)
	var driver := SpawnsFirst.new()
	driver.name = "Driver"
	spawner_identity.get_parent().add_child(driver)
	spawner_identity.behaviours = [driver]
	driver.identity = spawner_identity
	driver._bind(GSNetConfig.new())
	driver.host = host
	driver.peer = 4
	driver.at_tick = 3
	var registered: GSResult = host.registry.register(spawner_identity, 0, 0, host.config)
	_check("mid-tick: the driver entity registered", registered.ok)
	keep.append(spawner_identity)

	for tick in range(1, 7):
		host.server_tick(tick)
	_check("mid-tick: peer 4's entity exists, spawned during tick 3", driver.spawned
		and not host.registry.owned_by(4).is_empty())
	_check("mid-tick: interest asked about the late observer (%d asks)" % probe.asks_with_observer,
		probe.asks_with_observer > 0)
	_check("mid-tick: never asked about an observer that was not frozen (%d asks)" % probe.unfrozen_asks,
		not GSParallel.available() or probe.unfrozen_asks == 0)
	_check("mid-tick: every freeze was undone",
		not host.registry.owned_by(4)[0].is_position_frozen())

	for identity: GSNetIdentity in host.registry.all():
		var body := identity.get_parent()
		if body != null and body.is_inside_tree():
			body.get_parent().remove_child(body)
	remove_child(host)
	host.free()


## How far ahead of the wall clock [method _threads_scenario] starts each tick's budget window (ms): an hour, so no box stall rolls it.
var _scenario_window_ahead_ms := 3_600_000

## A stall (ms) [method _threads_scenario] takes once at tick 15, inside the snapshot, after sending to peer 6; 0 is none.
var _scenario_stall_ms := 0


## One run of [method _test_snapshot_threads]'s game; everything it sent and kept, as bytes.
func _threads_scenario(
	label: String, workers: int, variant: String = ""
) -> Dictionary:
	const PEERS := 10
	const ENTITIES := 40
	const TICKS := 40

	var host := _parts_manager(label, true, 320)
	host.config.snapshot_workers = workers
	# 1500 B per window of ten ticks (the window is scripted below): well under what the
	# entities in view want, so the accumulator decides who waits.
	host.config.per_client_budget = 1500
	var distance := GSNetInterestDistance.new()
	distance.radius = 14.0
	distance.evaluation_interval_sec = 0.0
	host.interest = distance
	# Every run compares bytes with another run, so lingering expires on the snapshot clock counted in
	# ticks: on the wall clock a run slowed by a loaded machine let a leaver go ticks earlier (the
	# "thin" and installed-core comparisons failed now and then on 4 extra entries).
	host.config.snapshot_clock_from_tick = true
	var tick_clock := variant == "tickclock"
	if tick_clock:
		# A cache that expires on the snapshot clock too: a run that stalls on the wall clock
		# ("Slow") must send what one that does not sends.
		distance.evaluation_interval_sec = 0.1
	if variant == "thin":
		distance.far_every = 3
		distance.far_distance = 6.0
		distance.far_tiers = 2
		# And an aim cone: each peer's own looks a different way (set where they spawn).
		distance.aim_cone_deg = 40.0
		host.config.peer_send_budget = 4
	if variant == "vis":
		distance.visibility = _scenario_rooms()
		distance.visibility_audible_radius = 2.0
	if variant == "nan":
		host.config.max_entities_per_snapshot = 12
	if variant == "onepart" or variant == "twoparts":
		host.config.max_snapshot_parts = 1 if variant == "onepart" else 2
	var rich := variant == "cache" or variant == "grid" or variant == "coded"
	if rich:
		# A cached answer is kept for good and expired by hand below (a wall-clock interval
		# would expire at a different tick in each run); a leaver lingers for good.
		var strategy: GSNetInterest = distance
		if variant == "grid":
			var grid := GSNetInterestGrid.new()
			grid.cell_size = 8.0
			grid.radius = 14.0
			strategy = grid
			host.interest = grid
		strategy.evaluation_interval_sec = 1.0e6
		# Staggered: three phases, a peer a tick each third.
		host.config.snapshot_rate = 20
		host.config.stagger_snapshots = true

	var payloads: Array = []
	var peers_fed := {}
	var stall := {"tick": 0, "ms": _scenario_stall_ms}
	host.send_fn = func(peer_id: int, payload: PackedByteArray, d: int) -> void:
		if d == GSNetMessage.Delivery.UNRELIABLE:
			payloads.append([peer_id, payload])
			peers_fed[peer_id] = true
			if int(stall["ms"]) > 0 and int(stall["tick"]) == 15 and peer_id == 6:
				OS.delay_msec(int(stall["ms"]))
				stall["ms"] = 0
	host.start()
	var factory := (func(c: Dictionary) -> Node: return _build_rich(c, true)) if variant == "coded" \
		else (func(c: Dictionary) -> Node: return _build_counted(c, true)) if variant == "computed" \
		else (_build_rich if rich else _build_counted)
	host.spawner.register_factory(&"counted", factory)

	var modern := host.messages.schema_payload()
	host.messages.features = 0
	var legacy := host.messages.schema_payload()
	host.messages.features = GSNetMessageRegistry.FEATURE_UNCHANGED_RUNS | GSNetMessageRegistry.FEATURE_INPUT_LEAD
	for i in PEERS:
		var peer := 2 + i
		host.add_peer(peer)
		var _adopted: GSResult = host.receive(modern if i % 2 == 0 else legacy, peer)

	var behaviours: Array[Counted] = []
	for i in PEERS + ENTITIES:
		# The first ten are the peers' own (the observers interest measures from).
		var owner := 2 + i if i < PEERS else 0
		var spawned: GSNetIdentity = host.spawner.spawn(&"counted", owner, Transform3D.IDENTITY, 0).value
		spawned.interest_linger_sec = 1.0e6 if rich else 0.2 if tick_clock else 0.0
		# Two always-relevant entities: the pinned path under a cache hit.
		spawned.always_relevant = rich and i >= PEERS and i < PEERS + 2
		if variant == "nan":
			spawned.always_relevant = i % 7 == 3
		if variant == "thin" and i < PEERS:
			spawned.interest_aim = Vector3(cos(float(i)), 0.0, sin(float(i)))
		behaviours.append(spawned.behaviours[0] as Counted)

	var states: Array = []
	var normal_states: Array = []
	var starved := 0
	var split := 0
	for tick in range(1, TICKS + 1):
		if tick_clock and label.ends_with("Slow"):
			OS.delay_msec(7)
		for i in behaviours.size():
			var c := behaviours[i]
			# A pure function of (entity, tick): a slow circle per entity, the peers' own
			# drifting through the crowd so the set in view changes.
			var phase := float(i) * 0.7 + float(tick) * (0.05 if i >= PEERS else 0.12)
			var r := 4.0 + float(i % 7) * 3.0
			var p := Vector3(cos(phase) * r, 0.0, sin(phase) * r)
			c.position = p
			(c.identity.get_parent() as Node3D).position = p
			# One observer and one other entity at a NaN position: the cap's sort on both paths.
			if variant == "nan" and (i == 0 or i == PEERS + 5):
				(c.identity.get_parent() as Node3D).position = Vector3(NAN, 0.0, 0.0)
			if tick % 3 != i % 3:
				c.velocity = Vector3(float((i + tick) % 5), 0.0, 0.0)
			if (tick + i) % 7 == 0:
				c.health = 100 - ((tick * 3 + i) % 60)
			c.grounded = (tick + i) % 4 != 0
			if c is Rich:
				var r2 := c as Rich
				r2.title = "unit-%d" % ((tick + i) % 6)
				r2.blob = PackedByteArray([i % 256, tick % 256, (i * tick) % 256]).slice(0, 1 + (tick + i) % 3)
				r2.rated = tick * 7 + i
			if c is Coded:
				var c2 := c as Coded
				c2.code = ["a", "bc", "def"].slice(0, (tick + i) % 4)
				c2.turn = float(tick * 37 + i * 11) - 400.0
				c2.facing = Quaternion(Vector3(0.3, 1.0, float(i % 3) - 1.0).normalized(), float(tick) * 0.21 + float(i))
				c2.aim = Vector3(cos(float(tick) * 0.1 + i), 0.2, sin(float(tick) * 0.1)) * 3.0
				c2.label = (tick / 4 + i) % 5

		# The budget's window is a wall-clock second, which one run can cross at a different tick from another; roll it every ten ticks instead,
		# started ahead of the wall clock (_scenario_window_ahead_ms): started now, a stalled box rolled it in one run and not in another.
		# "held" leaves the accumulators where they are (a native core keeps them until for_peer asks) and reads them every tenth tick only.
		var held := variant == "held"
		for i in PEERS:
			var w: GSNetBudget.PeerBudget = host.budget.record(2 + i) if held else host.budget.for_peer(2 + i)
			w.window_started_ms = Time.get_ticks_msec() + _scenario_window_ahead_ms
			if tick % 10 == 1:
				w.bytes_this_second = 0
		if rich and tick % 8 == 0:
			for cached: Dictionary in host.interest._cache.values():
				cached["at_ms"] = 0
			if host._native != null:
				host._native.call(&"expire_interest")
		var before := payloads.size()
		stall["tick"] = tick
		host.server_tick(tick)
		var per_peer := {}
		for k in range(before, payloads.size()):
			var peer: int = payloads[k][0]
			per_peer[peer] = int(per_peer.get(peer, 0)) + 1
		for peer: int in per_peer:
			if int(per_peer[peer]) > 1:
				split += 1

		# Lossy acks: each peer loses a different third, and the last never acks at all.
		for i in PEERS - 1:
			if (tick + i) % 3 != 0:
				var _acked: GSResult = host.receive_ack(2 + i, tick)

		var state := []
		var normal := []
		for i in PEERS:
			if held and tick % 10 != 0:
				var r: GSNetBudget.PeerBudget = host.budget.record(2 + i)
				starved += r.starved_this_tick
				state.append([r.starved_this_tick, r.bytes_this_second])
				normal.append([r.starved_this_tick, r.bytes_this_second])
				continue
			var b: GSNetBudget.PeerBudget = host.budget.for_peer(2 + i)
			starved += b.starved_this_tick
			state.append([b.accumulators, b.starved_ticks, b.bytes_this_second])
			normal.append([_sorted_dict(b.accumulators), _sorted_dict(b.starved_ticks), b.bytes_this_second])
		for c in behaviours:
			for i in PEERS:
				var view_state := c.peer_view_snapshot(2 + i)
				# The wall-clock times of a rate-limited send differ between runs; which
				# properties have one does not.
				if view_state.has("last_sent_ms"):
					for key in view_state["last_sent_ms"]:
						view_state["last_sent_ms"][key] = true
				state.append(view_state)
				normal.append(_normal_view(view_state))
		states.append(var_to_bytes(state))
		normal_states.append(var_to_bytes(normal))

	var out := {
		"payloads": payloads, "states": states, "peers_fed": peers_fed.size(),
		"starved": starved, "split": split,
		"normal_states": normal_states,
		"interest_native": host.native_core() != null and bool(host._native.call(&"describe").get("interest", false)),
	}
	for c in behaviours:
		var body := c.identity.get_parent()
		if body.is_inside_tree():
			body.get_parent().remove_child(body)
		body.free()
	remove_child(host)
	host.free()
	return out
