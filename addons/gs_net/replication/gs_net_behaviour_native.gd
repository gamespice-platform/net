@tool
extends "gs_net_behaviour_views.gd"

## The native snapshot core's view of a [GSNetBehaviour]: its declarations as a spec, and each value encoded at the bit offsets the core asks for.

var _native_props: Array[StringName] = []
## Declaration index -> [value, pads, encodings] of the last [method _native_encode], to answer an unchanged value without running the codec again.
var _native_encoded: Dictionary[int, Array] = {}


## The chain's statics (the direct-reads cache, the encode shortcuts switch), held outside it; see there.
const _Statics := preload("gs_net_behaviour_statics.gd")
var _net_statics: Script = _Statics


## -1 until [method listens_state_applied] works it out.
var _listens_state_applied := -1


## Off only to measure (and to test) what the two shortcuts in [method _native_encode] save. Stored in the statics script.
static var native_encode_shortcuts: bool:
	get:
		return _Statics.native_encode_shortcuts
	set(value):
		_Statics.native_encode_shortcuts = value
