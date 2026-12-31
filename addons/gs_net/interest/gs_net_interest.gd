@tool
class_name GSNetInterest
extends GSSimNetInterestHost

## Decides which entities a client is told about. Subclass to define your own rule. [b]The single
## biggest lever on server bandwidth.[/b] Sending every entity to every client is quadratic: 100
## players each hearing about 100 entities is 10,000 updates a tick.

const CHANNEL := "net.interest"
var _interest_log: Script = GSLog
## The default for a lookup that only reads (or replaces) a missing per-peer dictionary: shared and read-only.
const _EMPTY := {}

## Human-readable name, for `net_status`.
@export var strategy_name: String = "custom"

## Consulted at most this often per observer, in seconds. 0 evaluates every snapshot. Interest rarely
## changes as fast as state does.
@export_range(0.0, 5.0, 0.05) var evaluation_interval_sec: float = 0.25

## Entities past [member far_distance] are sent in one snapshot of this many, staggered by net id
## (1 is off). The observer's own are never thinned; keep it near
## [member GSNetConfig.interpolation_buffer] or far mirrors run out of samples.
@export_range(1, 16, 1) var far_every: int = 1

## Metres beyond which an entity counts as far for [member far_every]. 0 is never far.
@export var far_distance: float = 0.0

## Per-tag [member far_distance], as [code]tag -> metres[/code]; the first matching tag wins.
@export var far_distance_by_tag: Dictionary = {}

## Every peer that is far from an entity skips the same snapshots of it, rather than each its own.
## Peers in step then share one dirty set and one encoding of it (GSNetBehaviour's sharing);
## staggered per peer, each far peer is a different record and costs a full per-peer build.
@export var far_coherent: bool = false

## Distance bands past [member far_distance], each twice as far and sent half as often:
## band b (from 1) goes every [code]far_every << (b - 1)[/code] snapshots. 1 is one band.
## With a power-of-two [member far_every] and [member far_coherent] the bands nest, so they still share.
@export_range(1, 4, 1) var far_tiers: int = 1

## Degrees either side of the observer's [member GSNetIdentity.interest_aim] inside which a far
## entity never drops past the first band: it still goes every [member far_every], however far.
## What a scoped shooter looks at keeps enough samples for lag compensation. 0 is off.
@export_range(0.0, 180.0, 0.5) var aim_cone_deg: float = 0.0

## How fast the default [method _score] falls with distance: [code]priority / (1 + d * this)[/code].
## Under [member GSNetConfig.peer_send_budget] an entity's share of snapshots follows its score,
## so 0.1 sends one 100 m away about a tenth as often as one at your feet.
@export_range(0.0, 1.0, 0.001) var distance_falloff: float = 0.01

## Counts [method invalidate] calls, so the native core drops the caches it holds for this strategy.
var invalidation_serial: int = 0

## The core that builds this snapshot, null for none: [GSNetManager] sets it before it asks [method native_interest_ok].
## A game may have installed its own ([method GSNetManager.set_native_core]), so ask this object what it can do.
var native_core: Object = null

## observer peer_id -> {at_ms, ids: Dictionary}
var _cache: Dictionary[int, Dictionary] = {}

## observer peer_id -> {net_id: leave_at_ms}
var _lingering: Dictionary[int, Dictionary] = {}

## observer peer_id -> {capped: bool, warned: bool, since_tick: int}
var _cap_state: Dictionary[int, Dictionary] = {}


var _indexed: Array[GSNetIdentity] = []

## Switch for the packed per-snapshot copies below (A/B benches and parity checks turn it off).
static var use_packed: bool = true

## [member _indexed]'s frozen positions, owners and flags (bit 0 always_relevant, bit 1 has interest_tags),
## by index, built once per snapshot by [method index_snapshot] when every identity is frozen. Written
## only there, so a worker may read them. [member _packed_ok] says they are usable.
var _pk_pos: PackedVector3Array = PackedVector3Array()
var _pk_owner: PackedInt32Array = PackedInt32Array()
var _pk_flags: PackedByteArray = PackedByteArray()
var _packed_ok: bool = false
var _by_id: Dictionary[int, GSNetIdentity] = {}


func describe() -> Dictionary:
	return {
		"strategy": strategy_name,
		"interval": evaluation_interval_sec,
		"far_every": far_every,
		"far_distance": far_distance,
		"far_coherent": far_coherent,
		"far_tiers": far_tiers,
		"aim_cone_deg": aim_cone_deg,
		"cached_observers": _cache.size(),
		"capped_observers": _cap_state.values().filter(
			func(state: Dictionary) -> bool: return state["capped"]
		).size(),
	}
