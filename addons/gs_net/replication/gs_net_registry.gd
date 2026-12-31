class_name GSNetRegistry
extends GSSimNetRegistry

## The net-id table: which entities exist, and how to find one. Ids are allocated by the authority and
## never reused within a session.

var _registry_result: Script = GSResult

const CHANNEL := "net.registry"

## Ids fit this many bits on the wire.
const ID_BITS := 24
const MAX_ID := (1 << ID_BITS) - 1

## Emitted when an entity joins the table, on every peer.
signal registered(identity: GSNetIdentity)

## Emitted when one leaves.
signal unregistered(net_id: int, identity: GSNetIdentity)

## net_id -> GSNetIdentity
var _by_id: Dictionary = {}

## [method all]'s list, rebuilt (a new array, never changed in place) only after [member _by_id] changed or a member
## was freed, so a caller walking an older one is not disturbed. Several walks a frame (send, ack, interpolation).
var _all: Array[GSNetIdentity] = []
var _all_dirty := true

## Rises whenever [member _by_id] changes, so a walk can tell in one read that nothing left the table under it.
var _changes := 0

## [method predicted]'s list, and the [member _changes] and predicted version it was built at.
var _predicted: Array[GSNetIdentity] = []
var _predicted_at := -1
var _predicted_version := -1
## The entities with a behaviour that defines [code]_net_simulate[/code], and the [member _changes] and layout version it was built at.
var _simulated: Array[GSNetIdentity] = []
var _simulated_at := -1
var _simulated_layout := -1

## peer_id -> Array[int] of net_ids they own.
var _by_owner: Dictionary = {}

## Rises with every change to who owns what, so [method owned_by] may answer otherwise.
var owners_version: int = 0

var _next_id: int = 1
var _is_authority: bool = false
var _local_peer_id: int = 0

## Ids seen despawned, so a late snapshot for one is dropped quietly rather than
## logged as unknown every tick.
var _recently_removed: Dictionary = {}
const REMOVED_MEMORY := 256


func _init(p_is_authority: bool, p_local_peer_id: int) -> void:
	_is_authority = p_is_authority
	_local_peer_id = p_local_peer_id


func set_local_peer(peer_id: int) -> void:
	_local_peer_id = peer_id


func local_peer_id() -> int:
	return _local_peer_id


func is_authority() -> bool:
	return _is_authority


## Allocates the next id. Authority only.
func allocate_id() -> GSResult:
	if not _is_authority:
		return GSResult.fail(
			GSError.CODE_FORBIDDEN,
			"Only the authority allocates network ids.",
			"a client that allocates its own would collide with the server's"
		)

	if _next_id > MAX_ID:
		return GSResult.fail(
			GSError.CODE_STATE,
			"The network id space is exhausted.",
			"%d ids allocated this session; restart or widen ID_BITS" % _next_id  # perf-lint: allow string_build error path
		)

	var id := _next_id
	_next_id += 1
	return GSResult.success(id)


## Adds an entity to the table. [param net_id] of 0 allocates one, which is what the authority does.
func register(
	identity: GSNetIdentity,
	net_id: int,
	tick: int,
	config: GSNetConfig
) -> GSResult:
	if identity == null:
		return GSResult.fail(GSError.CODE_INVALID, "Null identity.")

	var assigned := net_id

	if assigned == 0:
		var allocated := allocate_id()
		if not allocated.ok:
			return allocated
		assigned = allocated.value

	if _by_id.has(assigned):
		var existing: GSNetIdentity = _by_id[assigned]
		if existing == identity:
			return GSResult.success(assigned)

		return GSResult.fail(
			GSError.CODE_STATE,
			"Network id %d is already in use." % assigned,
			"held by %s" % existing
		)

	# A client is told about ids the server allocated, so its own counter must stay
	# ahead of anything it has seen — otherwise a locally-spawned predicted entity
	# could take an id the server is about to use.
	if assigned >= _next_id:
		_next_id = assigned + 1

	_by_id[assigned] = identity
	_table_changed()

	if not _by_owner.has(identity.owner_peer_id):
		_by_owner[identity.owner_peer_id] = []
	(_by_owner[identity.owner_peer_id] as Array).append(assigned)
	owners_version += 1

	for behaviour in identity.behaviours:
		behaviour._bind(config)

	identity._on_registered(
		assigned, tick, _is_authority, _local_peer_id
	)

	registered.emit(identity)
	return GSResult.success(assigned)


## Re-parents ownership of an entity.
func change_owner(net_id: int, new_peer_id: int) -> GSResult:
	if not _by_id.has(net_id):
		return GSResult.fail(
			GSError.CODE_INVALID, "No entity with id %d." % net_id  # perf-lint: allow string_build error path
		)

	var identity: GSNetIdentity = _by_id[net_id]
	var previous := identity.owner_peer_id

	if _by_owner.has(previous):
		(_by_owner[previous] as Array).erase(net_id)

	if not _by_owner.has(new_peer_id):
		_by_owner[new_peer_id] = []
	(_by_owner[new_peer_id] as Array).append(net_id)
	owners_version += 1

	identity.set_owner_peer(new_peer_id, _local_peer_id)

	return GSResult.success(identity)


func ids() -> PackedInt64Array:
	var out := PackedInt64Array()
	for net_id in _by_id:
		out.append(net_id)
	out.sort()
	return out


## Entities carrying an interest tag.
func with_tag(tag: String) -> Array[GSNetIdentity]:
	var out: Array[GSNetIdentity] = []
	for identity in all():
		if identity.has_tag(tag):
			out.append(identity)
	return out


## Removes and returns every entity a peer owned. What a disconnect calls.
func take_owned_by(peer_id: int) -> Array[GSNetIdentity]:
	var taken: Array[GSNetIdentity] = owned_by(peer_id)

	for identity in taken:
		unregister(identity.net_id)

	_by_owner.erase(peer_id)
	owners_version += 1

	if not taken.is_empty():
		GSLog.debug(
			CHANNEL,
			"released entities owned by a departing peer",
			{"peer": peer_id, "count": taken.size()}
		)

	return taken


func count() -> int:
	return _by_id.size()


func clear() -> void:
	for net_id in _by_id.keys():
		unregister(net_id)
	_by_id.clear()
	_table_changed()
	_by_owner.clear()
	owners_version += 1
	_recently_removed.clear()


func describe() -> Dictionary:
	var owners := {}
	for peer_id in _by_owner:
		owners[peer_id] = (_by_owner[peer_id] as Array).size()

	return {
		"entities": _by_id.size(),
		"next_id": _next_id,
		"authority": _is_authority,
		"local_peer": _local_peer_id,
		"by_owner": owners,
	}
