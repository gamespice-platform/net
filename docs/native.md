<p align="right"><a href="README.md">← Back to docs</a></p>

# The native snapshot core

GameSpice Sim's `GSSimNetCore` is now required and is the only send path: `GSNetConfig.native`, `native_interest`, `native_reads` and the GDScript send are gone. What follows describes the C++ library it replaced, kept for its reasoning and measurements.

An optional C++ library (a GDExtension built with godot-cpp) that does the per-peer half of a server's snapshot send: what each peer is believed to hold, what is dirty for it, the encoding, and its snapshot parts. On by default since v0.1.23 (`GSNetConfig.native`; `GS_NET_NATIVE=0` or `--net-native=false` turns it off); the GDScript path is always there and is what runs whenever the library is off or cannot load. It changes no byte on the wire, so clients, browsers included, are unaffected and never load it.

## Why

At 100 players a snapshot's cost is bookkeeping, not bandwidth: a few microseconds per (peer, entity) pair of dictionary lookups, comparisons and small writes, about 30 000 pairs a snapshot. GDScript spends most of a 64 Hz server's 15.6 ms tick on it; the same rules in C++ take a fraction. What stays in GDScript is what a game can override: interest (relevance, thinning, scores, the cap), the budget's accumulator, `_net_read_property`, custom codecs, and the send.

## Turning it on

On by default (`GSNetConfig.native = true`; only a server builds snapshots). `GS_NET_NATIVE=0` or `--net-native=false` turns it off. The manager logs one line either way: `snapshots are built natively` with the library's path, or (INFO) `native snapshots unavailable; GDScript in use` with the reason (no library for this platform, not a desktop or server build, an ABI mismatch). `describe_lines()` has a `native` line. With `snapshot_workers` on as well, interest runs on GameSpice Core's workers as before and the builds on the library's own threads.

The library is looked for at `GSNetConfig.native_path` (`GS_NET_NATIVE_PATH`), else `addons/gs_net/native/gs_net_native.cfg`, else `gs_net_native/gs_net_native.cfg` next to the executable. It is a `.cfg`, not a `.gdextension`, so an editor or a client never loads it on its own; `GSNetNative.load_library()` loads it once per process when a server asks.

## Installing it on a server

Linux x86_64 binaries (`template_debug`, which the editor binary a server runs headless loads, and `template_release` for an exported server) are committed in `addons/gs_net/native/bin/`, so a Linux server needs nothing but the switch. Anywhere else, build it:

```bash
cd addons/gs_net/native
./build.sh all          # or debug / release; needs git, python3 and a C++17 compiler
```

`build.sh` clones the pinned godot-cpp into `~/.cache/gs-net-native` (`GS_NET_NATIVE_CACHE`), installs scons there in a venv if it is not on the path, and writes `bin/libgs_net_native.<platform>.<target>.<arch>`. A web export has nothing to load and never asks.

Every release tag also builds it on GitHub (`.github/workflows/release.yml`, job `native`): Linux x86_64 and arm64, Windows x86_64 (MSVC) and one macOS `universal` dylib. Each platform becomes `gs_net_native-<version>-<platform>.zip` (made by `ci/package.sh`; entries `addons/gs_net/native/bin/<library>`, unpacked at a project root), listed with its sha256 in `SHA256SUMS.natives` and `natives.json` on the release. The macOS dylib is attached twice, as `macos-arm64` and `macos-x86_64`.

A game gets them through GameSpice Bootstrap by pinning the tag in its `.gitignore`, directly above the addon's line:

```gitignore
# bootstrap-natives: gs-net v0.1.29 native/bin
/addons/gs_net
```

The third field is the library directory inside the addon. Bootstrap fetches the zip for the host platform, checks it against `SHA256SUMS.natives` and stamps `native/bin/.natives`. A library already in `native/bin/` for the host (the committed Linux ones, or your own build) is kept. `bootstrap.ps1 -Export` / `bootstrap.sh --export` copy `gs_net_native.cfg` and the release library into `gs_net_native/` beside the exported binary, the second place `GSNetNative` looks.

### A core the game makes

A game can hand the manager a core of its own (game-fatal-contact installs gs-sim's `GSSimNetCore`, which has `GSNetNative`'s methods) with `set_native_core(core, note)` (API 27): it sets `config.native` to match, so the manager never makes its own over it, and resets the send records only when the core changes; null keeps snapshots in GDScript. `native_core()` and `native_note()` read it back. Never write `_native` or `_native_note` from outside. netcode_demo's `native installed core` checks the same payloads as GDScript, and that null stays in GDScript.

## Interest in the library too

`GSNetConfig.native_interest` (on by default since v0.1.25; `GS_NET_NATIVE_INTEREST=0` or `--net-native-interest=false` turns it off), with `native` on, moves the rest of the per-peer pass into the library's build threads: `GSNetInterestDistance`'s relevance (the evaluation-interval cache, lingering, owner and always-relevant pins), thinning, scores, the entity cap and the budget's accumulator order, and `peer_send_budget`. GDScript keeps only the strategy's settings (`native_config`), the accumulator and starvation dictionaries (written in place by the library) and the entity-cap log lines (`note_cap`). `GSNetInterestDistance.visibility` (the map's PVS, [replication.md](replication.md#visibility-the-maps-pvs)) goes too: the tree, leaf clusters and decoded rows are copied once per `GSNetVisibility.serial`, each identity's cluster is walked once when the snapshot opens, and a malformed set is refused with an error rather than read out of bounds on a worker; a core without `visibility_supported` (asked of the installed core itself, `GSNetInterest.native_core`) makes `native_interest_ok()` false, so interest falls back to GDScript instead of ignoring the set. It applies only when the strategy is exactly `GSNetInterestDistance` with squared distances and no `always_tags`; any subclass, the grid or `GSNetInterestAll` keeps the GDScript interest and the library only builds. `GSNetInterest.invalidate()` bumps `invalidation_serial`, which the next snapshot passes down. The cache and lingering records live in the library while it is on, so `describe()`'s `cached_observers` reads 0.

Same selection and bytes: netcode_demo's `[native]` section runs the scripted ten-peer game with it on, inline and on three workers, for the base, coded, thinned and cached variants, and compares every payload (which is exactly the entities chosen, in order) and every budget record with GDScript; `snapshot_bench -- --hash --native-interest` prints the same digest as without.

## Reads in the library

When a snapshot opens, the core reads every behaviour's values and every identity's position. Before, that meant a GDScript call per behaviour (`GSNetBehaviour._native_values`) and per identity (`world_position`), about 18 us each: at 64 players on a 32-bot map, two thirds of `begin_snapshot`. `GSNetConfig.native_reads` (default 1; `GS_NET_NATIVE_READS` or `--net-native-reads`) reads them in the library instead: each declared property with `get`, `estimated_bits` only when the declaration count or the owner changes (GDScript keeps it by declaration count too), and the frozen position the snapshot already took. 0 is the GDScript call, the fallback. 2 does both and compares: a difference is counted (`describe()`'s `read_mismatches`), logged once, and GDScript's values are sent. A behaviour whose script overrides `_net_read_property`, `_native_values` or `estimated_bits` (or is not GDScript) is still read through `_native_values`: `_native_spec` says so per script (`_native_direct_reads`). netcode_demo's `native reads` checks run the base, coded and computed (an overridden `_net_read_property`) games in all three modes, inline and on three workers, against GDScript byte for byte, with no mismatch in mode 2.

## GameSpice Sim's snapshot codec

`GSNetBehaviour._encode` and `read_state` are one call each to gs-sim's `GSSimSnapshotCodec` (`GSNetSimCodec.create`, made when the behaviour's declarations are registered). There is no script loop and no switch: gs-sim is required.

- The library converts every built-in type, applies the values, marks the groups that changed, and calls the change handlers and `_net_state_applied`.
- A declaration only its `GSNetVar` converts (a custom codec, a string) comes back through `_codec_read` and `_codec_write`. Overrides of `_net_read_property` and `_net_write_property` still run.
- `on_change` handlers are read when the behaviour registers: set them in `_register_net_vars`, not later.

## GameSpice Sim's interpolator

The client's draw is gs-sim's only: `GSNetInterpolator` hands every push, prune, sample and `apply` to `GSSimInterpolator` (the `interp` module), which also holds the only copy of the remote samples, sizes and moves the buffer, and cuts a teleport. There is no GDScript interpolator behind it; without the library `apply` draws nothing. A behaviour whose script overrides `_net_write_property` is still called through it, and `_net_interpolated` follows each entity.

`GSNetConfig.sim_interp` and `sim_interp_tracks_only` are still read by nothing, kept so a game that sets them keeps loading.

With `GSNetConfig.lean_interp` (on by default, API 36, read when the interpolator is built) the library looks at an entity's behaviours and declarations only on the first draw after a push, or when one was freed, and reads `GSNetIdentity.predicted` as a field. It keeps each draw, so `drawn_at(net_id, property)` answers what the last frame showed even after a newer snapshot wrote the property (`keeps_draws()` says whether it can). `near_ids(net_ids, property, at, reach_sq)` (API 37) returns the indices of the entities that can stand within reach of a point, from that draw and the newest samples; the caller runs its exact test on those only. `view_targets(...)` (API 41) names each target of a shot by the sample pair and resume ease it was drawn with, in one call. Its `shot` is ten numbers: the command's tick, the cone's cosine (-2 names every one), the render tick, the newest sample tick on screen, whether that frame is fresh (1 or 0), the command's shared pair (-1, -1 for none), the clamp slack and extrapolation cap in ticks, and ease units per metre. `view_roster_targets(roster, ...)` (API 42) does the same over a `GSSimViewRoster`, whose rows the caller writes when a player joins, leaves, dies or comes back.

`GSNetManager.interpolate_frame` draws through `GSNetInterpolator.apply_frame(identities, server_tick)`, which works out the render tick, the extrapolation cap and the ease settings once a frame and goes straight to the library per entity (the GDScript path calls `apply` per entity, as before); it draws the same as `apply` called for each. Measured on the staging laptop (staging02 down), debug build, 31 remote entities with four interpolated properties and a light `_net_interpolated`: 74 to 61 us a frame native, the GDScript path unchanged (136 us). What is left in the native 61 us is the library's own per-entity calls back into the behaviours (`set`, `_net_interpolated`); batching those is gs-sim's.

## What it keeps the same

Every rule of `GSNetBehaviour._collect_dirty`, `write_state`, `_sync_view` / `_trim_view` and `GSNetManager._send_to_peer` is ported line for line: audiences, `max_rate`, epsilon, `once()`, owed-until-confirmed, lost sends going dirty again, the ack window, the budget, parts at the MTU and under `max_snapshot_parts` (a library without `takes_part_cap` always cuts into up to 16, so a lower cap lets it go for GDScript), the unchanged tail, the input lead. Floats are compared and quantised as GDScript does them (doubles; vectors as single-precision `Vector3`, built without fused multiply-add). A value the library cannot convert the way `GSNetVar.write` would (a custom codec, an unusual type in a declaration) is encoded by GDScript when the snapshot opens, at each bit of a byte it could start at if it may align, and copied in. The records of what each peer holds live in the library while it is on; `peer_view_state`, `peer_view_snapshot`, `forget_peer` and `reset_baseline` answer from it.

netcode_demo's `[native]` section is the proof: every encoder against `GSNetVar.write` at every pad on random values, then the scripted ten-peer game of `[snapshot threads]` (loss in the acks, a starving budget, parts, both wire formats, strings, bytes, a rate limit, a custom codec, rotations, thinning, the grid) built by GDScript and by the library, inline and on three threads, payload for payload and view for view. `tools/snapshot_bench.tscn -- --hash --native` prints the digest of a 100-player run to compare against the same run without `--native`. Without the library built the section checks the fallback instead.

A change to any of those GDScript methods is a change to `src/gs_net_native_core.cpp` too, and to `GSNetNative.ABI` and `abi_version()` when the GDScript side's calls change.

With interest in the library, each peer's priority accumulators and starved-tick counts live in the core (a `BudgetStore` per peer: a hash map to dense slots, kept in first-insertion order), not in the `PeerBudget` dictionaries: the build threads used to read and write those Dictionaries for every entity in view of every peer, which kept the main thread waiting at the join. `submit_peer_interest`'s ninth `info` entry says whether to load the store from the dictionaries (the first submit to this core, or after `for_peer`); otherwise the core keeps what it has. `PeerBudget._native` names the core holding newer values, and `GSNetBudget.for_peer` copies them back (`export_budget`, same order as the dictionaries would have) before anyone reads them; the counters-only calls (`remaining`, `begin_tick`, `note_packet`...) use `record`, which does not. netcode_demo's `native interest held` run reads the budgets every tenth tick only and still matches GDScript. ABI 3.

ABI 4: both submits end `info` with the peer's acked ring (`GSNetManager.acked_ring`): its size, then its ticks (`info[8]` for `submit_peer`, `info[9]` after the load flag for `submit_peer_interest`). `sync_view` promotes a send whose own tick is in it, as `GSNetBehaviour._sync_view` does; a size that does not match what follows refuses the submit. Measured on PH (`tools/snapshot_bench.tscn --peers=32 --npcs=213 --ticks=400 --warm=40 --native-interest --workers=8 --hash`, four alternating rounds each, same hash): join 1.05 ms to 0.90, submit 0.31 to 0.35, join plus submit 1.36 to 1.25 ms; the whole snapshot (8.9 ms) moves within its noise.

`take_ready()` streams the results: with workers, `_send_snapshots_native` takes every peer that is built and has all the peers before it built (the in-order prefix, so the send order is the one-batch order), sends it, and asks again; the main thread helps build while nothing is ready. `finish_snapshot` then returns only what `take_ready` did not, and without workers (or with a library that lacks `take_ready`) everything still comes back from `finish_snapshot`, as before. The ABI does not change: the GDScript checks `has_method(&"take_ready")`. Measured on PH (`tools/snapshot_bench.tscn -- --peers=64 --npcs=63 --ticks=400 --warm=40 --native-interest --workers=W --hash`, three alternating rounds each, the same hash in all 36 runs): 4 workers, join 1.05 to 0.38 ms and apply 0.75 to 0.98, join plus apply 1.81 to 1.36 ms; 8 workers, join 0.69 to 0.46 ms and apply 0.82 to 1.0; no workers unchanged. Submitting each peer while the next ones were still being frozen was tried and dropped: on the same bench it made the freeze and the submit 0.8 ms slower each, more than it saved at the join.

## What it costs

`tools/snapshot_bench.tscn -- --peers=100 --npcs=213 --hash --split`, one dev VM, debug library, mean of 60 snapshots: GDScript 108.5 ms, native 26.1 ms, native with 4 workers 24.6 ms; the same digest each time. What is left is interest, ranking and the per-entity reads, all GDScript.

A whole zombie-survival server tick (`tools/server_probe.tscn -- --n=N --rate=64 --acks --lead=45`, about 230 NPCs, 768 ticks, mean ms per tick, snapshot send / whole tick, on a shared VM with other jobs running):

| Players | GDScript | GDScript, 4 workers | native | native, 4 workers |
| --- | --- | --- | --- | --- |
| 100 | 134.8 / 177.3 | 96.2 / 142.1 | 33.9 / 76.6 | 26.9 / 71.7 |
| 128 | 181.0 / 235.3 | 120.4 / 176.1 | 49.1 / 103.4 | 33.8 / 87.7 |

The snapshot send drops about fourfold; the rest of that tick (bots, brains, players) is the game's and is now the larger part.

Interest in the library (`--native-interest`), same bench (100 peers, 213 NPCs, mean of 60 snapshots, same digest in every row): GDScript 125.1 ms, native 27.7, native with interest 12.1, native with interest and 4 workers 6.4 (native with 4 workers and GDScript interest: 22.2).

Profile of the playlot load server, 100 swarm clients (ms per snapshot call, staging, native on, 127 entities): interest 35.0, submit 8.9, apply 5.1, begin 1.2, join 0.3, so GDScript interest was 70% of a 52 ms send; with native interest on, send 19 ms and tick 66.2 -> 33.8 ms avg (p99 76.9 -> 37.5), with 4 workers as well send 15.7 and tick 30.7. A server now defaults to tickrate 66 with the snapshot rate derived per game (`AirdriftGame.snapshot_rate_for`), so these ticks are 66 Hz ticks. Encoding itself is not redundant: the library keeps per-peer baselines and encodes only what is dirty for each peer.

## Snapshot batch

`GSNetSnapshotBatch` (`snapshot/gs_net_snapshot_batch.gd`, gs-sim's `GSSimSnapshotBatch`) decodes a client's whole snapshot in one native call for the remote entities it holds: every behaviour's state is decoded, set on the properties and `_baseline`, `_net_state_applied` is called (only for a behaviour whose decoded values changed, with `GSNetConfig.skip_unchanged_state_applied`), and the values go to the script track and the native interpolator. An entity is held after the script has applied it once, if every declaration is native, none has a change handler and `GSNetBehaviour.batch_writes` is on. Anything else, and any body that does not decode cleanly, is left to the per-entity script with the reader back at that entity, so errors, logs and counters stay the script's. It cannot be turned off; `netcode_demo`'s "snapshot batch parity" compares both paths over random snapshots, and "hook skip parity" the skip on and off. A remote player whose snapshot changed only its movement can have that hook done natively: `bind_state_mirror` (API 35) names the state, the body node, the tick property and the guards, and `GSNetConfig.state_mirrors` (default on) switches it live; `hooks_mirrored()` counts them. `bind_state_copies` (API 40) adds the declarations the hook only copies into another object, so a health or flag change needs no hook either. With `GSNetConfig.reconcile_once_per_frame` it also holds a predicted entity (API 44) whose behaviours' values are read and written directly (`_net_read_property` and `_net_write_property` not overridden): the server's state is read under the prediction, `_net_state_applied` called, the prediction put back, and the server's values queued for `flush_reconcile`. `apply_tail` (API 44) applies a part's list of unchanged entities to everything held; the script applies the rest of the list. `last_changed()` lists the entities of the last native apply whose values changed; `hooks_skipped()` counts the calls saved.

## Prediction

`GSNetPredictor` (`prediction/gs_net_predictor.gd`) runs in gs-sim's `GSSimPredictor`; there is no script predictor: the remembered ticks, the comparison with the server, the rewind, the replay, the corrections being eased and every counter live in the library, and a tick of every predicted entity (`predict_all`) or a whole reconcile (`reconcile_now`) is one call. `GSNetInput.Buffer.mirror` pushes each input there as it is written, so a replay never asks the script for one. Still script, called from the library: `_net_apply_input`, `_net_simulate`, `_net_predicts`, `_net_state_applied` (only where it is overridden), `GSNetIdentity.world_position`, an overridden `_net_read_property` or `_net_write_property`, and `GSNetVar.matches` for directions, quaternions, strings, bytes and custom codecs. `world_extent` and `max_speed` are read when an entity is first bound, so set them before connecting. `netcode_demo`'s "native prediction" overrules one now and then and wants the correction eased. `GSNetRegistry.predicted()` is kept between calls (`all()` already was): read it, do not change it.

## Writer packing

`GSNetWriter` packs its bit fields in gs-sim's `GSSimNetBits` (the `net_bits` module): `write_bits` (and everything built on it: varints, floats, angles, quaternions) only queues the value and width, and one native `pack` call writes the queue into the bytes when they are read (`to_bytes`, `to_reader`) or before a byte append or run copy. A client's input batch is over a hundred fields, so that is one native call instead of a hundred script loops. The bytes are the script's to the bit; the only difference is at the 4 MiB ceiling, where a field that does not fit is refused whole instead of written in part (the writer is `overflowed` and its bytes discarded either way). gs-sim's `examples/net_writer_selftest.tscn` runs 400 seeded mixes of every write through both and compares bytes, lengths, `overflowed` and reads.

## Reading by layout

`GSNetReader.read_fields(layout, names)` (API 39) reads a whole message body from rows of `(kind, bits, min, max)` (`GSNetReader.Field`), one name per row, into a dictionary with `ok`. It is one native call (`GSSimNetBits.unpack`) for the body. A `LIST` row reads its next rows once per item, a `MAP` row its next two as key and value, and an `OPTIONAL` row ends an older sender's body there, and a `FLAG` row (API 46) is a bit that, when clear, passes over the next rows it covers (flags nest; not inside a list or map). API 47 adds `WHEN`, which reads nothing and passes over the next `bits` rows unless the named `UINT` row `min` rows back shares a bit with `max`, and `TUPLES`, a list whose items are arrays of their values in order, its count sent less `min`, a `FLAG` allowed inside an item. A row with an empty name is read and not kept. When `ok` is false, fields may be missing.

A command does the same by declaring `GSNetInput._wire_layout()` and `_wire_names()` (API 46), a property per row (`move`, or `cmd:yaw` for a member's). `read_batch` then hands the packet to gs-sim's `GSSimInputRead` (the `input_read` module), which reads every command and sets its fields in one call, and `neutralised` reads its copy the same way; `GSNetInputWire` keeps the layout and the native reader once per script. The bytes do not change. Without the library, or with `GSNetInputWire.native = false`, the script reads: the command's own `_read` where it has one, else the layout. A `_read` overridden in a subclass of the script that declares the layout wins over gs-sim, logged once. Rows a clear `FLAG` passes over keep the value the command already had; `round_trip` therefore reads into a new command and takes its properties over, so they hold their defaults, as on the server. In a debug build the first command of each script proves its layout against its `_read` over random bits; one that differs is an error and the script reads. `GSNetInputWire.differences(command)` is the same check for a game's test. `netcode_demo`'s "input wire" compares by hand, by layout and native.

Writing is native too (API 50, gs-sim 129): `round_trip`, `neutralised` and `write_batch` are one call each to gs-sim's `GSSimInputWire`, which gathers a command's properties, writes the bits and, for the first two, reads them back into a new command. A `FLAG` row without a name is taken as set when the first named row behind it holds zero or more (an absent value being -1); a command whose `_write` decides otherwise can hand its fields over with `native_row()` and `native_targets()` instead, as `GSSimInputBatch.push_command` takes them. The first command of each script, in every build, compares the library's bits with `_write`'s over 17 commands; if any differ, or a value does not fit its field, the script writes.

A `GSNetClock` runs in gs-sim's `GSSimNetClock`: `advance`, `sync_from_server`, `note_input_lead` and `note_engine_frame` are one call each, and the numbers come back into the clock's own members, so everything that reads them is unchanged. A server's clock (`advance_authority`) and a subclass run there too; there is no script clock.

`GSNetHistory` keeps its samples in gs-sim's `GSSimNetHistory`: one call records a tick from the identities, one rewinds the world, one restores it. A behaviour that redefines `_net_record_history` is asked for its extra state from inside the call. A subclass that redefines a recording or rewinding method still runs in GDScript.
