@tool
class_name GSNetBehaviour
extends "gs_net_behaviour_receive.gd"

## A component whose properties replicate. The class a game subclasses most.
##
## Declare what replicates in [method _register_net_vars]; dirty tracking, quantisation, audience filtering, rate limiting and change callbacks follow. Properties are read by name ([method Object.get]); override [method _net_read_property] to compute one.


## How many properties one behaviour may replicate: the count of changed ones and each one's
## index both travel in 6 bits, and the writer masks silently, so a 64th
## would be sent as a count of 0 and the 65th as index 0. Private: the width is the wire's.
const _MAX_NET_VARS := 63


## Declares a replicated property. Returns the [GSNetVar] for chaining.
##
## Past [constant _MAX_NET_VARS] it is refused with an error and returned unregistered, rather than aliasing another property.
func replicate(property: StringName, type: GSNetVar.Type) -> GSNetVar:
	var declaration := GSNetVar.make(property, type)
	declaration.bind_config(_config)
	if net_vars.size() >= _MAX_NET_VARS:
		push_error("%s: replicate(%s) refused, a behaviour replicates at most %d properties (6-bit index)." % [name, property, _MAX_NET_VARS])  # perf-lint: allow string_build setup error path
		return declaration
	net_vars.append(declaration)
	return declaration


## Declares a property with a custom codec.
##
## Shorthand for [code]replicate(name, CUSTOM).codec(w, r)[/code], the path for any type GameSpice Net does not know.
func replicate_custom(
	property: StringName,
	writer_fn: Callable,
	reader_fn: Callable
) -> GSNetVar:
	return replicate(property, GSNetVar.Type.CUSTOM).codec(writer_fn, reader_fn)


## Called by the manager before [method _register_net_vars].
func _bind(config: GSNetConfig) -> void:
	_config = config

	if _registered:
		return

	net_vars.clear()
	_register_net_vars()

	for declaration in net_vars:
		declaration.bind_config(config)

	_registered = true
	_sim_codec = GSNetSimCodec.create(self)
	_Statics.layout_version += 1

	# A behaviour that declares nothing is legal — it may exist only for
	# _net_simulate — but it is also what a forgotten _register_net_vars looks like.
	if net_vars.is_empty():
		GSLog.debug(
			CHANNEL,
			"behaviour declares no replicated properties",
			{"node": name}
		)


func is_bound() -> bool:
	return _registered


## The server's whole state for this behaviour as of the snapshot just read, on a receiving peer: what
## it carried, and for everything else what the server last sent.
func authoritative_values() -> Dictionary:
	var out := {}
	_authoritative_into(out)
	return out


## Every property's value as the server last sent it, on a receiving peer, whether or not the snapshot just read carried it. Unlike [method authoritative_values] it keeps a rate-limited property's last value: for drawing, the best answer there is.
##
## What the manager hands the interpolator for a remote entity; the properties themselves hold the interpolator's blend.
func received_values() -> Dictionary:
	var out := {}

	for declaration in net_vars:
		if _baseline.has(declaration.property):
			out[declaration.property] = _baseline[declaration.property]

	return out


## The current value of every replicated property.
##
## For snapshots, for debugging, and for handing a whole entity to a late joiner.
func snapshot_values() -> Dictionary:
	var out := {}
	for declaration in net_vars:
		out[declaration.property] = _net_read_property(declaration.property)
	return out


## Estimated bits a full update costs, for the bandwidth budget.
func estimated_bits(peer_id: int) -> int:
	# Asked once per entity per peer per snapshot, and its answer depends only on
	# whether the peer is the owner (see [method GSNetVar.visible_to]) -- so two
	# numbers, worked out once and again only if the declarations change.
	var is_owner: bool = peer_id == identity.owner_peer_id
	if _estimate_for != net_vars.size():
		_estimate_owner = -1
		_estimate_other = -1
		_estimate_for = net_vars.size()
	var cached := _estimate_owner if is_owner else _estimate_other
	if cached >= 0:
		return cached
	var total := 6
	for declaration in net_vars:
		if declaration.visible_to(peer_id, identity.owner_peer_id):
			total += 6 + declaration.estimated_bits()
	if is_owner:
		_estimate_owner = total
	else:
		_estimate_other = total
	return total


var _estimate_owner: int = -1
var _estimate_other: int = -1
var _estimate_for: int = -1


func find_var(property: StringName) -> GSNetVar:
	for declaration in net_vars:
		if declaration.property == property:
			return declaration
	return null


# Worker-thread variants of [method collect_for_peer], [method write_state] and [method state_bits], used when [member GSNetConfig.snapshot_workers] is set. Copies on purpose: routing the inline path through an [EncodeCache] cost every game about 14%.
# A change to one is a change to both; netcode_demo's [snapshot threads] section compares them byte for byte.
# A worker writes only the live [PeerView] of its own peers (made on the manager's thread first).


## Every property read once for a native snapshot, then the two bandwidth estimates and the
## declaration count the spec was made for.
func _native_values() -> Array:
	var out: Array = []
	for property in _native_props:
		out.append(_net_read_property(property))
	var owner: int = identity.owner_peer_id
	out.append(estimated_bits(owner))
	out.append(estimated_bits(owner + 1))
	# -1 once a core let go of this behaviour (unregistered): the core adopts it again, views reset.
	out.append(net_vars.size() if _native_core != null else -1)
	return out
