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


var _estimate_owner: int = -1
var _estimate_other: int = -1
var _estimate_for: int = -1
