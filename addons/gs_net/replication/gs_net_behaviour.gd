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


var _net_writer: Variant = GSNetWriter
var _net_var_type: Script = GSNetVar
var _field_types: Dictionary = GSNetVar.Type
var _custom_kind: int = GSNetVar.Type.CUSTOM


var _estimate_owner: int = -1
var _estimate_other: int = -1
var _estimate_for: int = -1
