class_name GSNetBudget
extends RefCounted

## Per-client bandwidth budget with a priority accumulator. [b]The problem.[/b] Interest management
## decides [i]what[/i] a client could receive.

static var _tables: Object = ClassDB.instantiate(&"GSSimNetTables") if ClassDB.class_exists(&"GSSimNetTables") else null

const CHANNEL := "net.budget"

## Per-peer state: accumulators and spending.
class PeerBudget extends RefCounted:
	var peer_id: int

	## net_id -> accumulated priority
	var accumulators: Dictionary = {}

	## net_id -> ticks since this entity was last sent to this peer.
	var starved_ticks: Dictionary = {}

	## Bytes sent in the current second.
	var bytes_this_second: int = 0
	var packets_this_second: int = 0
	var window_started_ms: int = 0

	## Rolling averages, for reporting.
	var bytes_per_sec: float = 0.0
	var packets_per_sec: float = 0.0

	## Entities skipped this tick because the budget ran out.
	var starved_this_tick: int = 0
	var total_starved: int = 0

	## Whether the tick that just ended starved anything, so the log can report the
	## edges rather than the condition. See [method GSNetBudget.begin_tick].
	var was_starving: bool = false

	## The GSSimNetCore holding newer [member accumulators] and [member starved_ticks] than these
	## two dictionaries (its native-interest builds keep them between snapshots), or null.
	## [method GSNetBudget.for_peer] writes them back first.
	var _native: Object = null

	## The GSSimNetCore counting this peer's sends, so newer than every counter above, or null; and the
	## [member GSNetMessageRegistry.peers_version] it was loaded at. [method GSNetBudget.record] reads them back first.
	var _ledger: Object = null
	var _ledger_at: int = -1

	func _init(p_peer_id: int) -> void:
		peer_id = p_peer_id
		window_started_ms = Time.get_ticks_msec()

	## The counters in the order [code]GSSimNetCore.submit_ledger[/code] loads them.
	func ledger_counters() -> PackedFloat64Array:
		return PackedFloat64Array([  # perf-lint: allow alloc only for a peer the native core does not hold yet
			bytes_this_second, packets_this_second, window_started_ms, bytes_per_sec, packets_per_sec,
			starved_this_tick, total_starved, 1.0 if was_starving else 0.0,
		])


var config: GSNetConfig

## peer_id -> PeerBudget
var _peers: Dictionary[int, PeerBudget] = {}

## The clock of the snapshot being sent (ms), or -1 for the wall clock; the window rolls at it for every peer.
## Read per call, a window that ran out mid-snapshot gave later peers a fresh second the pooled and
## native builds (which ask every [method remaining] up front) did not, and they sent different bytes.
var snapshot_now_ms: int = -1


func _init(p_config: GSNetConfig) -> void:
	config = p_config


## The peer's record, with [member PeerBudget.accumulators] and [member PeerBudget.starved_ticks]
## current (written back from the native core if it holds them).
# native-twin: GSSimNetTables.for_peer
func for_peer(peer_id: int) -> PeerBudget:
	return _tables.for_peer(self, peer_id)


## The peer's record without writing the native core's budget back: for the counters only.
## Its two dictionaries may be stale (see [member PeerBudget._native]).
# native-twin: GSSimNetTables.record
func record(peer_id: int) -> PeerBudget:
	return _tables.record(self, peer_id)


## Takes the peer's counters back from the native core, if it has a record; its next send loads them again.
func release_ledger(peer_id: int) -> void:
	if _peers.has(peer_id):
		record(peer_id)


func forget_peer(peer_id: int) -> void:
	_peers.erase(peer_id)


## Grows every candidate's accumulator, then returns them in send order. [param scores] maps net_id to
## this tick's relevance, from the interest strategy.
# native-twin: GSSimNetTables.accumulate
func accumulate(
	peer_id: int,
	candidates: Array[GSNetIdentity],
	scores: Dictionary
) -> Array[GSNetIdentity]:
	return _tables.accumulate(self, peer_id, candidates, scores)


## Snapshots an entity may go unsent before its priority starts climbing.
var starvation_ticks: int = 10

## How hard the starvation boost pushes. Higher bounds the wait tighter and gives
## nominal priority less say.
var starvation_weight: float = 1.0


## Records that an entity was sent, resetting its accumulator.
func note_sent(peer_id: int, net_id: int, bytes: int) -> void:
	var budget := for_peer(peer_id)
	budget.accumulators[net_id] = 0.0
	budget.starved_ticks[net_id] = 0
	budget.bytes_this_second += bytes


## Records an entity that could not be sent this tick.
func note_starved(peer_id: int) -> void:
	var budget := record(peer_id)
	budget.starved_this_tick += 1
	budget.total_starved += 1


## Whether [param bytes] more may be sent to this peer this second.
func can_spend(peer_id: int, bytes: int) -> bool:
	if config.per_client_budget <= 0:
		return true

	_tables.roll(self, peer_id)
	return record(peer_id).bytes_this_second + bytes <= config.per_client_budget


## Bytes still available to this peer this second; a megabyte when the budget is unlimited.
# native-twin: GSSimNetTables.remaining
func remaining(peer_id: int) -> int:
	return _tables.remaining(self, peer_id)


## Whether another packet may be sent this second.
func can_send_packet(peer_id: int) -> bool:
	if config.per_client_packet_rate <= 0:
		return true

	_tables.roll(self, peer_id)
	return record(peer_id).packets_this_second < config.per_client_packet_rate


# native-twin: GSSimNetTables.note_packet
func note_packet(peer_id: int, bytes: int) -> void:
	_tables.note_packet(self, peer_id, bytes)


## Clears the per-tick starvation counter. Call at the start of each snapshot.
# native-twin: GSSimNetTables.begin_tick
func begin_tick(peer_id: int) -> void:
	_tables.begin_tick(self, peer_id)


## The log line of a peer whose budget ran out ([param starving]) or keeps up again.
static func log_starving(peer_id: int, starving: bool, starved: int, bytes: int, limit: int, total: int) -> void:
	if starving:
		GSLog.debug(CHANNEL, "a peer's budget ran out", {  # perf-lint: allow alloc only on a starvation edge
			"peer": peer_id, "starved": starved, "bytes_this_second": bytes, "budget": limit,
		})
	else:
		GSLog.debug(CHANNEL, "a peer's budget is keeping up again", {  # perf-lint: allow alloc only on a starvation edge
			"peer": peer_id, "total_starved": total
		})


func peer_ids() -> PackedInt64Array:
	var out := PackedInt64Array()
	for peer_id in _peers:
		out.append(peer_id)
	out.sort()
	return out


func describe_peer(peer_id: int) -> Dictionary:
	if not _peers.has(peer_id):
		return {}

	_tables.roll(self, peer_id)
	var budget := for_peer(peer_id)

	return {
		"peer": peer_id,
		"bytes_per_sec": int(budget.bytes_per_sec),
		"packets_per_sec": int(budget.packets_per_sec),
		"budget": config.per_client_budget,
		"utilisation": "%.0f%%" % (
			budget.bytes_per_sec / maxf(1.0, float(config.per_client_budget)) * 100.0
		),
		"tracked": budget.accumulators.size(),
		"starved": budget.total_starved,
	}


func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()
	out.append("%-8s %-12s %-10s %-8s %s" % [
		"peer", "bytes/s", "packets/s", "used", "starved"
	])

	for peer_id in peer_ids():
		var d := describe_peer(peer_id)
		out.append("%-8d %-12s %-10d %-8s %d" % [
			peer_id,
			GSPaths.format_bytes(int(d["bytes_per_sec"])),
			int(d["packets_per_sec"]),
			str(d["utilisation"]),
			int(d["starved"]),
		])

	return out


func clear() -> void:
	_peers.clear()
