<p align="right"><a href="README.md">← Back to docs</a></p>

# API levels

`GSNetApi.LEVEL` (`addons/gs_net/gs_net_api.gd`) goes up by one when a game can call something new. Add a row here with each raise.

Switches back to GDScript named below (`GSNetWriter.native_pack`, `native_unpack`, `GSNetClock.native`, `use_script`, `GSNetHistory.native_enabled`, `GSNetInputWire.native`, `GSNetConfig.native*`) are gone: GameSpice Sim is required.

| Level | Added |
| --- | --- |
| 7 | GSNetClock.adopt_tick_rate(rate) |
| 8 | GSNetBehaviour.extrapolated_value(property, velocity_property, tick) and GSNetConfig.remote_extrapolation_sec |
| 17 | GSNetVar.server_driven() / client_predicts |
| 18 | GSNetInput.Buffer.push_batch(inputs), the lead measured per packet |
| 19 | GSNetManager.snapshot_due() |
| 20 | GSNetVar.Type.PACKED_FLOAT32 and of_length(count) |
| 21 | GSNetConfig.max_snapshot_parts |
| 22 | GSNetIdentity.interest_aim and GSNetInterest.aim_cone_deg |
| 23 | GSNetBehaviour.net_replaying |
| 24 | GSNetInterpolator.track_samples / newest_tick / has_track and GSNetConfig.sim_interp_tracks_only |
| 25 | GSNetInterpolator.bind_mirror / unbind_mirror / mirror_count (a copy-only _net_interpolated done natively) and GSNetBehaviour.listens_state_applied() (a snapshot apply skips the inherited no-op _net_state_applied) |
| 26 | GSNetConfig.skip_unchanged_state_applied (default on: _net_state_applied only when a read changed a value), GSNetBehaviour.state_applied_every_snapshot, GSNetSnapshotBatch.last_changed / hooks_skipped |
| 27 | GSNetManager.set_native_core(core, note) / native_core() / native_note() (a game installs its own snapshot core) |
| 28 | GSNetConfig.snapshot_clock_from_tick (the snapshot clock counts ticks, for hand-driven or compared servers) |
| 29 | GSNetConfig.native_submit_batch (every peer's native interest submit in one GSSimNetCore.submit_peers_interest call) |
| 30 | the GSNetBehaviour statics live in replication/gs_net_behaviour_statics.gd, so the script graph is freed at exit |
| 31 | GSNetConfig.sim_interp_tracks_only defaults on; GSNetInterpolator.native_tracks_only is the process-wide fallback |
| 32 | GSNetWriter.native_pack (a writer's write_bits calls packed in one GSSimNetBits.pack call when gs-sim is installed) |
| 33 | GSNetClock.pace_hold (default on: the pace from a Theil-Sen line over 10.5 s, one arrival a step, kept across an in-session anchor) |
| 34 | GSNetIdentity.predicted (is_predicted as a field, kept by the authority/is_owner/is_authoritative setters; hot loops read it) |
| 35 | GSNetSnapshotBatch.bind_state_mirror / hooks_mirrored and GSNetConfig.state_mirrors (a remote player's movement-only _net_state_applied done natively) |
| 36 | GSNetInterpolator.drawn_at / keeps_draws and GSNetConfig.lean_interp (gs-sim draws a frame without asking the scripts for their behaviours) |
| 37 | GSNetInterpolator.near_ids (which entities can stand near a point, so a caller tests only those) |
| 38 | GSSimPredictor in GSNetPredictor (it holds the prediction: a tick or a reconcile in one call; the native_predict switch is gone) and a kept GSNetRegistry.predicted() |
| 39 | GSNetReader.read_fields (a message body read by a layout, in one GSSimNetBits.unpack call when gs-sim has it) and native_unpack |
| 40 | GSNetSnapshotBatch.bind_state_copies (declarations a _net_state_applied only copies into another object, done by the state mirror) |
| 41 | GSNetInterpolator.view_targets (a firing command's targets named by their own sample pair and ease, in one gs-sim call) |
| 42 | GSNetInterpolator.view_roster_targets (view_targets over a roster gs-sim keeps, so no caller lists its living players for a shot) |
| 43 | GSNetConfig.replay_time_share (after a dear reconcile flush the next waits, so replays keep to a share of the time) |
| 44 | GSNetSnapshotBatch holds predicted entities (register_predicted, with reconcile_once_per_frame) and applies the unchanged list (apply_tail), so a whole snapshot is one or two gs-sim calls; GSNetInterpolator.near_between (who a mover can touch where its view had them) |
| 45 | The teleport cut (GSNetConfig.teleport_distance) is made by gs-sim for every push, so an entity held by GSNetSnapshotBatch is cut too; GSNetTeleportCut.held_from |
| 46 | GSNetInput._wire_layout and _wire_names (a command declares its fields; gs-sim reads a packet of them in one call, GSNetInputWire), GSNetReader.Field.FLAG and VEC2_RANGE, an empty read_fields name; needs gs-core 68 (GSNativeHooks) |
| 47 | GSNetReader.Field.WHEN (rows written only with a bit of an earlier field set) and TUPLES (a counted list of arrays, each with its own flags); an older gs-sim refuses a layout with either and the script reads. GSNetInputWire.differences(command): what its layout reads otherwise than its _read; debug builds check each layout this way at its first command, and a wrong one is an error and the script reads |
| 48 | GSNetHistory.sample_at (an entity at a tick) and native_enabled: gs-sim's GSSimNetHistory holds the lag-compensation samples and records, rewinds and restores in one call each |
| 49 | GSNetStats.note_sent_many, GSNetBudget.release_ledger and log_starving, GSNetRegistry.owners_version, GSNetMessageRegistry.peers_version; with gs-sim 47 the core keeps each peer's acks, features and budget counters between snapshots (submit_ledger and finish_ledger, one call each a snapshot) |
| 50 | GSNetInputWire writes too (writes, round_trip, copy, write_batch, adopt): with gs-sim 129 GSNetInput.round_trip, neutralised and write_batch are one call each; round_trip of a command with a layout reads into a new command |
| 51 | GSNetClock.native, is_native(), use_script() and stall_count(): with gs-sim 130 a client's clock runs in GSSimNetClock, one call an advance, a snapshot or a lead report; a server's clock and a subclass stay in script |
| 52 | Needs gs-sim 337: the manager's tick, frame, send and receive, the clock's calls, the message registry's decode and dispatch and the rate counters run in gs-sim (GSSimNetFrame, GSSimNetPackets, GSSimNetClockFrame), with no script twin; the public methods and what a game overrides stay |
| 53 | Needs gs-sim 349: the registry's lists, the per-peer budget, the snapshot settings and the latency queue are read and kept by gs-sim (GSSimNetTables, GSSimNetLatency), with no script twin. GSNetRegistry.simulated and GSNetBudget's sort helpers are gone |
| 54 | Needs gs-sim 351: `GSNetInput.read_batch` and `write_batch`, `receive_ack` and `receive_ack_payload` are gs-sim's; a game's Rust match port reads, acks and queues an input packet without calling them. |
| 55 | `GSNetInput.Buffer.overflow_count` (counted by gs-sim 388): commands dropped past the queue's capacity before the simulation took them |
| 56 | Needs gs-sim 403: gs-sim reads a client's snapshot, its unchanged list and the entity it reconciles without asking a script, and `GSNetSnapshotBatch.apply`, `apply_tail`, `take_predicted` and `GSNetBehaviour.apply_unchanged` are gone. A stock interest strategy is read by gs-sim; a game's own is asked only for what it overrides |
| 57 | Gone with the move into GameSpice Sim (needs 1129): `GSNetConfig.history_samples`. |
