class_name GSNetRegistry
extends RefCounted

## The net-id table: which entities exist, and how to find one. Ids are allocated by the authority and
## never reused within a session.

const CHANNEL := "net.registry"

## Ids fit this many bits on the wire.
const ID_BITS := 24
const MAX_ID := (1 << ID_BITS) - 1
## The default for an [member _by_owner] lookup that only iterates: shared and read-only.
const _NO_IDS := []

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

const _Statics := preload("gs_net_behaviour_statics.gd")
## [method predicted]'s list, and the [member _changes] and predicted version it was built at.
var _predicted: Array[GSNetIdentity] = []
var _predicted_at := -1
var _predicted_version := -1
## [method simulated]'s list, and the [member _changes] and layout version it was built at.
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


func _table_changed() -> void:
	_all_dirty = true
	_changes += 1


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


## Removes an entity from the table. Does not free the node. Freeing is the caller's decision: a
## despawn may mean "destroyed" or "left my interest set", and only the caller knows which.
func unregister(net_id: int) -> GSResult:
	if not _by_id.has(net_id):
		return GSResult.fail(
			GSError.CODE_INVALID, "No entity with id %d." % net_id  # perf-lint: allow string_build error path
		)

	# [b]The node may already be gone.[/b] The registry holds identities it does not own.
	var stored: Variant = _by_id[net_id]

	if not is_instance_valid(stored):
		_by_id.erase(net_id)
		_table_changed()
		owners_version += 1
		for owner_id in _by_owner:
			(_by_owner[owner_id] as Array).erase(net_id)
		_remember_removed(net_id)
		unregistered.emit(net_id, null)
		return GSResult.success(null)

	var identity: GSNetIdentity = stored

	_by_id.erase(net_id)
	_table_changed()

	if _by_owner.has(identity.owner_peer_id):
		(_by_owner[identity.owner_peer_id] as Array).erase(net_id)
		owners_version += 1

	_remember_removed(net_id)

	identity._on_unregistered()
	unregistered.emit(net_id, identity)

	return GSResult.success(identity)


func _remember_removed(net_id: int, now_ms: int = Time.get_ticks_msec()) -> void:
	_recently_removed[net_id] = now_ms

	if _recently_removed.size() > REMOVED_MEMORY:
		# Drop the oldest. An exact LRU is not worth it — this only suppresses log
		# spam, and being wrong means one extra warning.
		var oldest := -1
		var oldest_at := 0x7FFFFFFFFFFFFFFF  # get_ticks_msec passes 31 bits after 24.8 days
		for id in _recently_removed:
			if int(_recently_removed[id]) < oldest_at:
				oldest_at = int(_recently_removed[id])
				oldest = id
		if oldest >= 0:
			_recently_removed.erase(oldest)


## Whether an id was recently removed. Lets a receiver drop a late update for a despawned entity
## without logging it as unknown — which would otherwise fire every tick until the sender notices.
func was_recently_removed(net_id: int) -> bool:
	return _recently_removed.has(net_id)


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


func get_identity(net_id: int) -> GSNetIdentity:
	var identity: GSNetIdentity = _by_id.get(net_id)
	# An identity whose node was freed without unregistering would be a dangling
	# reference. Cleaning up here keeps a missed despawn from becoming a crash.
	if identity != null and not is_instance_valid(identity):
		_by_id.erase(net_id)
		_table_changed()
		return null
	return identity


func has(net_id: int) -> bool:
	return get_identity(net_id) != null


## Every identity still worth walking, and the freed ones dropped as they are found. The same array until the registry
## changes: read it, do not change it.
func all() -> Array[GSNetIdentity]:
	if not _all_dirty:
		var whole := true
		for i in _all.size():
			# Untyped, as below: a freed member must not fail the read itself.
			var held: Variant = _all[i]
			if not is_instance_valid(held):
				whole = false
				break
		if whole:
			return _all
	var out: Array[GSNetIdentity] = []
	var stale: Array[int] = []

	for net_id in _by_id:
		# Untyped, so the assignment itself cannot be the error being guarded against.
		var found: Variant = _by_id[net_id]

		if not is_instance_valid(found):
			stale.append(int(net_id))
			continue

		out.append(found as GSNetIdentity)

	for net_id in stale:
		_by_id.erase(net_id)
		_table_changed()
		GSLog.debug(CHANNEL, "dropped an entity that was freed without being unregistered", {
			"net_id": net_id,
		})

	_all = out
	_all_dirty = false
	return out


func ids() -> PackedInt64Array:
	var out := PackedInt64Array()
	for net_id in _by_id:
		out.append(net_id)
	out.sort()
	return out


## Entities owned by a peer.
func owned_by(peer_id: int) -> Array[GSNetIdentity]:
	var out: Array[GSNetIdentity] = []
	_owned_into(peer_id, out)
	return out


## [method owned_by], appended to [param out]: for a caller that clears and refills one
## list every tick rather than taking a new one. A copy all the same, so the caller may
## register or unregister entities while walking it.
func _owned_into(peer_id: int, out: Array[GSNetIdentity]) -> void:
	for net_id in _by_owner.get(peer_id, _NO_IDS):
		var identity := get_identity(net_id)
		if identity != null:
			out.append(identity)


## Entities carrying an interest tag.
func with_tag(tag: String) -> Array[GSNetIdentity]:
	var out: Array[GSNetIdentity] = []
	for identity in all():
		if identity.has_tag(tag):
			out.append(identity)
	return out


## Entities the local peer predicts. The same array until one is added, freed or changes [member GSNetIdentity.predicted]:
## read it, do not change it.
func predicted() -> Array[GSNetIdentity]:
	if not _all_dirty and _predicted_at == _changes and _predicted_version == _Statics.predicted_version:
		var whole := true
		for i in _predicted.size():
			var held: Variant = _predicted[i]
			if not is_instance_valid(held):
				whole = false
				break
		if whole:
			return _predicted
	var out: Array[GSNetIdentity] = []
	for identity in all():
		if identity.predicted:
			out.append(identity)
	_predicted = out
	_predicted_at = _changes
	_predicted_version = _Statics.predicted_version
	return out


## Those of [param everyone] ([method all]'s list) with a behaviour that defines [code]_net_simulate[/code], in the same
## order: asking the rest is a call each per tick for nothing. The same array until an entity or its behaviours change.
func simulated(everyone: Array[GSNetIdentity]) -> Array[GSNetIdentity]:
	if _simulated_at == _changes and _simulated_layout == _Statics.layout_version:
		return _simulated
	var out: Array[GSNetIdentity] = []  # perf-lint: allow alloc only when an entity came, went or changed
	for identity in everyone:
		var own: Array[GSNetBehaviour] = []  # perf-lint: allow alloc as above
		for behaviour in identity.behaviours:
			if _simulates(behaviour.get_script()):
				own.append(behaviour)
		identity.simulate_behaviours = own
		identity.asks_simulate = _asks(identity.get_script())
		if not own.is_empty():
			out.append(identity)
	_simulated = out
	_simulated_at = _changes
	_simulated_layout = _Statics.layout_version
	return out


static func _asks(script: Script) -> bool:
	var id := script.get_instance_id()
	if not _Statics.asks_simulate.has(id):
		_Statics.asks_simulate[id] = not GSNativeHooks.overrides(script, GSNetIdentity, ["can_simulate"]).is_empty()  # perf-lint: allow alloc once per identity script
	return _Statics.asks_simulate[id]


static func _simulates(script: Script) -> bool:
	var id := script.get_instance_id()
	if not _Statics.simulates.has(id):
		_Statics.simulates[id] = not GSNativeHooks.overrides(script, GSNetBehaviour, ["_net_simulate"]).is_empty()  # perf-lint: allow alloc once per behaviour script
	return _Statics.simulates[id]


## Removes and returns every entity a peer owned. What a disconnect calls.
func take_owned_by(peer_id: int) -> Array[GSNetIdentity]:
	var taken := owned_by(peer_id)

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
