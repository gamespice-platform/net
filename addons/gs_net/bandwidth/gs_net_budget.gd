class_name GSNetBudget
extends GSSimNetBudget

## Per-client bandwidth budget with a priority accumulator. [b]The problem.[/b] Interest management
## decides [i]what[/i] a client could receive.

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

var config: GSNetConfig

## peer_id -> PeerBudget
var _peers: Dictionary[int, PeerBudget] = {}

## The clock of the snapshot being sent (ms), or -1 for the wall clock; the window rolls at it for every peer.
## Read per call, a window that ran out mid-snapshot gave later peers a fresh second the pooled and
## native builds (which ask every [method remaining] up front) did not, and they sent different bytes.
var snapshot_now_ms: int = -1


func _init(p_config: GSNetConfig) -> void:
	config = p_config


## Snapshots an entity may go unsent before its priority starts climbing.
var starvation_ticks: int = 10

## How hard the starvation boost pushes. Higher bounds the wait tighter and gives
## nominal priority less say.
var starvation_weight: float = 1.0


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

	GSNetConfig._tables.roll(self, peer_id)
	var budget: PeerBudget = for_peer(peer_id)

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
