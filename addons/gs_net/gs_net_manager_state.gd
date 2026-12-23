@tool
extends Node

## State and constants of [GSNetManager], in a base so the snapshot code can sit in files of
## their own. Nothing here is used on its own.

const CHANNEL := "net"
const SERVICE := &"gs_net_manager"

## The most parts one snapshot is cut into, and the reason the part trailer is four bits a
## field. Entities that would need a seventeenth wait for the next snapshot.
## Defined on [GSNetConfig] so the config does not name this class (the two parsers would hold each other).
const MAX_SNAPSHOT_PARTS := GSNetConfig.MAX_SNAPSHOT_PARTS

## A split snapshot's trailer: the part's index and the part count less one, four bits each.
const SNAPSHOT_PART_TRAILER_BITS := 8

## Where a snapshot's 12-bit entity count starts, after the 32-bit tick.
const SNAPSHOT_COUNT_BIT := 32

## The first byte of a snapshot part's tail when it lists unchanged entities (docs/wire.md#unchanged-entities).
## A client from before the tail reads it as part 15 of 1 and refuses it as a bad trailer; it is
## never sent to one, but a mistake in that gate fails loudly.
const UNCHANGED_TAIL_MARK := 0x0F

## A tail is the mark, the runs and an always-present part trailer, so at least this many bits
## follow the last entity. A part without one has a trailer of 8 bits or nothing, plus under a
## byte of padding: fewer than this. The receiver tells them apart by what is left.
const UNCHANGED_TAIL_MIN_BITS := 16

## The most entities one tail may list, on a client reading one. A bound on what a hostile
## or broken server can make a client loop over, far above any game's relevant set.
const MAX_UNCHANGED_LISTED := 1 << 16

## The input lead a snapshot part may end with, after its trailer: the least arrival lead and the
## input tick measured on less the snapshot's tick, twelve signed bits each. Only to a client whose
## schema says [constant GSNetMessageRegistry.FEATURE_INPUT_LEAD] (docs/wire.md#the-input-lead).
const INPUT_LEAD_FIELD_BITS := 12
const INPUT_LEAD_BITS := 2 * INPUT_LEAD_FIELD_BITS

## Snapshot ticks remembered for [member _seen_ticks]. More than a part arriving behind its
## tick's other parts could plausibly be late by.
const SEEN_TICKS_KEPT := 16

## Emitted each simulation tick, after entities have been simulated.
signal ticked(tick: int)

## Emitted on the server after a snapshot is built and sent.
signal snapshot_sent(tick: int, peer_count: int)

## Emitted on a client when a snapshot has been applied.
signal snapshot_applied(tick: int)

## Emitted when an entity is spawned or despawned, on every peer.
signal entity_spawned(identity: GSNetIdentity)
signal entity_despawned(net_id: int)

## A peer's message schema cannot work with this one: a type one end REQUIRES that the other lacks.
## [param error] is CODE_VERSION with a readable sentence. GameSpice Net owns no connection and cannot drop
## the peer, so the host (GameSpice Game's [code]GSGameNetcode[/code]) kicks with [code]error.message[/code].
signal peer_schema_refused(peer_id: int, error: GSError)

@export_group("Role")

## Whether this process is the authority.
@export var is_server: bool = false

## This peer's id. 1 is the server in Godot's numbering.
@export var local_peer_id: int = 1:
	set(value):
		local_peer_id = value
		# The registry keeps its own copy, taken at setup, and decides `is_owner` (so `is_predicted`)
		# from it. A client learning its peer id from a handshake after setup would otherwise register
		# its own occupant as somebody else's and walk a round trip behind its keyboard.
		if registry != null:
			registry.set_local_peer(value)

## Run the tick loop in [method Node._physics_process]. Off when the host drives ticks itself (a
## dedicated server with its own loop, or a test stepping deterministically).
@export var auto_tick: bool = true

## Suffix for this manager's [GSRegistry] name. Two managers in one process (a listen server, a
## test running both sides) would both claim [code]gs_net_manager[/code]; set "server" and "client"
## so each registers under its own scoped name ([method GSRegistry.register_scoped]).
@export var service_scope: StringName = &""

@export_group("Configuration")

@export var config: GSNetConfig = null

@export var config_file: String = "user://gs_net.json"

@export_group("Strategies")

## Interest rule. Defaults to [GSNetInterestDistance].
##
## Swap freely, including at runtime — the cache is invalidated on assignment.
@export var interest: GSNetInterest = null:
	set(value):
		interest = value
		if value != null:
			value.invalidate()

@export_group("Wiring")

## Where to find or create the spawner.
@export var spawner_ref: GSNodeRef = null

var clock: GSNetClock = null
var registry: GSNetRegistry = null
var spawner: GSNetSpawner = null
var messages: GSNetMessageRegistry = null
var budget: GSNetBudget = null
var stats: GSNetStats = null

## Client-side only.
var interpolator: GSNetInterpolator = null
var predictor: GSNetPredictor = null

## Server-side only.
var history: GSNetHistory = null

## How a payload reaches a peer: [code]func(peer_id: int, payload: PackedByteArray, delivery: GSNetMessage.Delivery)[/code].
## A peer id of 0 means broadcast. Set by the host; without it the manager simulates but sends
## nothing, which is what a single-player or replay session wants.
var send_fn: Callable = Callable():
	get:
		return _send_fn if not latency.delaying() else _delayed_send
	set(value):
		if value != _delayed_send:
			_send_fn = value

## Artificial client latency (`cl_latency_baseline`), both directions. Idle unless [member GSNetLatency.requested] is set.
var latency := GSNetLatency.new()

var _send_fn: Callable = Callable()

## peer_id -> GSNetInput.Buffer, on the server.
var _input_buffers: Dictionary = {}

## Local input history, on a client.
var _local_inputs: GSNetInput.Buffer = null

## net_id -> [identity, tick, values, held]: the newest snapshot's state for each predicted entity,
## waiting for [method flush_reconcile] ([member GSNetConfig.reconcile_once_per_frame]).
var _pending_reconcile: Dictionary[int, Array] = {}

## The emptied dictionary [method flush_reconcile] swaps with [member _pending_reconcile], so a flush
## makes none.
var _reconcile_spare: Dictionary[int, Array] = {}

## The default for a [member _pending_reconcile] lookup that finds nothing: shared and read-only.
const _NO_PENDING: Array = []

## Reconciliations a flush saved by keeping only the newest snapshot's, for [method describe].
var _reconciles_coalesced: int = 0

## Flushes under this cost never hold the next one back ([member GSNetConfig.replay_time_share]).
const REPLAY_FREE_USEC := 4000

## The longest a snapshot waits for its reconcile, whatever the last one cost.
const REPLAY_HOLD_MAX_USEC := 250000

## When the next flush may run, in [method Time.get_ticks_usec]; 0 when nothing holds it back.
var _replay_due_usec: int = 0

## Flushes put off by [member GSNetConfig.replay_time_share], for [method describe].
var _flushes_held: int = 0

# perf_counters(): running totals, never reset, so any reader can difference two reads.
var _perf_snapshots: int = 0
var _perf_snapshot_usec: int = 0
var _perf_reconciles: int = 0
var _perf_reconcile_usec: int = 0
var _perf_replayed_ticks: int = 0
var _perf_client_ticks: int = 0
var _perf_predict_usec: int = 0
var _perf_server_ticks: int = 0
var _perf_server_sim_usec: int = 0
var _perf_server_send_usec: int = 0
var _perf_server_input_usec: int = 0
var _perf_server_check_usec: int = 0
var _perf_server_history_usec: int = 0
## Where a snapshot's time goes, running wall-clock totals in microseconds: freeze and interest prepare, the shared property reads, per-peer relevance and ranking, per-peer build and send, thaw. See [method GSNetManager.perf_counters].
var _ph_prepare_usec: int = 0
var _ph_reads_usec: int = 0
var _ph_interest_usec: int = 0
var _ph_build_usec: int = 0
var _ph_thaw_usec: int = 0
var _ph_snapshots: int = 0
## Native path: handing the entities to the core (it reads every property here).
var _ph_begin_usec: int = 0

## peer_id -> newest snapshot tick they have acknowledged, on the server.
var _acks: Dictionary = {}

## peer_id -> every snapshot tick it has acknowledged lately, on the server: a PackedInt64Array holding tick t at
## t % size (-1 empty), sized from the ack window ([method _acked_ring_size]). See [method GSNetManager.acked_ring]:
## a view synced late promotes a send whose own tick was acked instead of resending it.
var _acked_rings: Dictionary = {}

## peer_id -> whether that peer has ever acknowledged anything. Acknowledgements are optional (the
## host owns the client-to-server path), so until one arrives an unconfirmed snapshot is assumed
## delivered once it ages out of the window. See [GSNetBehaviour.PeerView].
var _ack_wired: Dictionary = {}

## peer_id -> the newest snapshot tick when the peer was added. Server side.
var _peer_added_tick: Dictionary = {}

## peer_id -> consecutive ticks with no input, and the last input it sent. Server side.
var _starved_ticks: Dictionary = {}
var _last_inputs: Dictionary = {}

## Input tick at which the newest snapshot arrived, and the ticks predicted on a held
## input since (GSNetConfig.prediction_hold_sec). Client side.
var _snapshot_heard_tick := -1
var _held_ticks := 0

## Newest tick a snapshot was built for, on the server: the bound on what a peer may claim to have
## acknowledged. An acknowledgement is client-controlled, and one naming a tick not yet reached
## would promote state that was never sent.
var _last_snapshot_tick: int = 0

## Newest snapshot tick applied in full, on a client. What [method ack_tick] reports.
var _applied_snapshot_tick: int = 0

## Client side: the newest snapshot tick any part of which has been read, which parts are applied
## in full (a bitmask), and how many parts it was sent in (0 until the last is read). -1 before any,
## so a first snapshot at tick 0 is not a repeat. See [method receive_snapshot].
var _receiving_tick: int = -1
var _receiving_mask: int = 0
var _receiving_total: int = 0

## Client side: the last few snapshot ticks seen, so a second part of a tick is not counted
## by [GSNetStats] as a repeated or a recovered snapshot.
var _seen_ticks: Array[int] = []

## Server side: snapshots that went out in more than one part, and the largest part sent.
## See [member GSNetConfig.mtu].
var snapshots_split: int = 0
var largest_part_bytes: int = 0

## Server side: entities listed as unchanged rather than written with an empty body, in all,
## and the bytes their headers would have cost (36 bits for a one-behaviour entity, against
## a few bits per run of ids). See [code]docs/wire.md#unchanged-entities[/code].
var unchanged_listed: int = 0
var unchanged_bytes_saved: int = 0

## Server side: snapshot parts that carried a client's input lead. See
## [code]docs/wire.md#the-input-lead[/code].
var input_leads_sent: int = 0

## Whether the one warning about an entity too big for [member GSNetConfig.mtu] on its own
## has been logged. Once per manager: it is a property of the game's declarations, not of
## a moment, and a warning per snapshot would be twenty a second.
var _warned_oversize: bool = false

## Whether the one warning about a snapshot that filled every part has been logged.
var _warned_parts: bool = false

## Connected peers, on the server.
var _peers: Array[int] = []

## Why the last snapshot was built on this thread when [member GSNetConfig.snapshot_workers]
## asked for workers ("" when it was not), for the one log line per change and for
## [method describe_lines].
var _snapshot_threads_reason: String = "off"
var _snapshot_threads_note: String = ""

## The native snapshot core ([GSNetNative]) while [member GSNetConfig.native] is on and it
## loaded; [member _native_note] is what happened, for [method describe_lines].
var _native: Object = null
var _native_note: String = ""
var _native_tried: bool = false
var _interest_fallback_logged: bool = false

## Snapshots built on workers, and the last one's peers, tasks and fork-to-join time.
var _snapshot_pooled: int = 0
var _snapshot_pooled_peers: int = 0
var _snapshot_pooled_workers: int = 0
var _snapshot_join_usec: int = 0
## Running totals over the pooled snapshots, split where the time goes: the main thread's
## freeze and property reads before the fork, the fork to join, and the apply after it. The
## fork-to-join part is the only one more workers shorten.
var _snapshot_prep_usec_total: int = 0
var _snapshot_join_usec_total: int = 0
var _snapshot_apply_usec_total: int = 0
## Native path only: interest and ranking for every peer (workers included), then handing the
## lists to the core. Both sit between prep and join, and were the unmeasured half of a snapshot.
var _snapshot_interest_usec_total: int = 0
var _snapshot_submit_usec_total: int = 0
## Suites only: a pooled build treats its peer as never having acknowledged anything, so the
## threads-on run must come out different from the threads-off one. What proves the byte
## comparison is armed, and that it compares the pooled path at all.
var _test_skew_pooled: bool = false

var _running: bool = false
var _ticks_since_snapshot: int = 0
var _reassembler := GSNetPacket.Reassembler.new()
var _message_limiter: GSRateLimiter = null


## When [method interpolate_frame] last ran, for the interpolation buffer's rate limit.
var _last_frame_usec: int = 0

## Observers frozen by [method _freeze_job] because they were registered after the tick's
## identity list was read; thawed with the rest.
var _late_frozen: Array[GSNetIdentity] = []


func _observer_for(peer_id: int) -> GSNetIdentity:
	var owned := registry.owned_by(peer_id)
	return owned[0] if not owned.is_empty() else null


func _delayed_send(peer_id: int, payload: PackedByteArray, delivery: GSNetMessage.Delivery) -> void:
	latency.hold(func() -> void:
		if _send_fn.is_valid():
			_send_fn.call(peer_id, payload, delivery))  # perf-lint: allow dynamic_call the transport is a Callable the game supplies


## The ticks [param peer_id] has acknowledged lately: tick t sits at [code]t % size()[/code], an empty slot is -1, an empty
## array means none recorded. Server side. [method GSNetBehaviour.sync_peer_acks] reads it so a send is promoted when its
## own snapshot was acked, not only when it is the newest ack: a view is synced only when its entity is collected.
func acked_ring(peer_id: int) -> PackedInt64Array:
	var ring: Variant = _acked_rings.get(peer_id)
	return ring if ring != null else PackedInt64Array()


## Twice the ack window in ticks: every pending send is younger than the window when it is
## synced, so its slot cannot have been reused by a newer ack. Follows the config live.
func _acked_ring_size() -> int:
	return 2 * config.ack_window_snapshots * config.ticks_per_snapshot()


func _note_acked(peer_id: int, tick: int) -> void:
	var size := _acked_ring_size()
	var ring: PackedInt64Array = _acked_rings.get(peer_id, PackedInt64Array())
	if ring.size() != size:
		ring = PackedInt64Array()
		ring.resize(size)
		ring.fill(-1)
	ring[tick % size] = tick
	_acked_rings[peer_id] = ring
