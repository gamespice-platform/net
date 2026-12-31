@tool
extends "gs_net_behaviour_views.gd"

## The native snapshot core's view of a [GSNetBehaviour]: its declarations as a spec, and each value encoded at the bit offsets the core asks for.

var _native_props: Array[StringName] = []
## Declaration index -> [value, pads, encodings] of the last [method _native_encode], to answer an unchanged value without running the codec again.
var _native_encoded: Dictionary[int, Array] = {}


## This behaviour's declarations for the native core: [code][properties, declarations,
## net_vars.size(), direct reads][/code], one PackedFloat64Array per declaration in [method GSNetVar.write]'s
## terms; the last says whether the core may read the values itself ([method _native_direct_reads]).
func _native_spec() -> Array:
	_native_props = []
	var slot_of := {}
	var decls: Array = []
	for declaration in net_vars:
		if not slot_of.has(declaration.property):
			slot_of[declaration.property] = _native_props.size()
			_native_props.append(declaration.property)
		decls.append(GSNetSimCodec.spec_row(declaration, slot_of[declaration.property]))
	return [_native_props, decls, net_vars.size(), _native_direct_reads()]


## What [method GSNetBehaviour._native_values] calls; a script that overrides any of them is read through it.
const _NATIVE_READ_HOOKS: Array[StringName] = [&"_net_read_property", &"_native_values", &"estimated_bits"]
## The chain's statics (the direct-reads cache, the encode shortcuts switch), held outside it; see there.
const _Statics := preload("gs_net_behaviour_statics.gd")
var _net_statics: Script = _Statics


## Whether the native core may read this behaviour's values without [method GSNetBehaviour._native_values]: only when every script down to [GSNetBehaviour] is GDScript and none overrides a read
## hook ([method Script.get_script_method_list] lists a method once per defining script, so an override shows as one more).
func _native_direct_reads() -> bool:
	var script := get_script() as Script
	if script == null:
		return false
	var cache: Dictionary = _Statics.by_script_id
	var key := script.get_instance_id()
	if cache.has(key):
		return cache[key]
	var base := script
	var ok := true
	while base != null and base.get_global_name() != &"GSNetBehaviour":
		ok = ok and base is GDScript
		base = base.get_base_script()
	ok = ok and base != null and _native_hook_counts(script) == _native_hook_counts(base)
	cache[key] = ok
	return ok


## Whether anything listens to [method GSNetBehaviour._net_state_applied]: a script down to [GSNetBehaviour] overrides it, or
## one is not a GDScript (it cannot be told). False lets a snapshot apply skip the call to the inherited no-op; worked out once.
func listens_state_applied() -> bool:
	if _listens_state_applied < 0:
		_listens_state_applied = 1 if _overrides(&"_net_state_applied") else 0
	return _listens_state_applied == 1


## -1 until [method listens_state_applied] works it out.
var _listens_state_applied := -1


## Whether gs-sim's predictor may set this behaviour's properties itself on a rewind: [member GSNetBehaviour.batch_writes]
## is on and no script overrides [method GSNetBehaviour._net_write_property].
func _native_direct_writes() -> bool:
	return batch_writes and not _overrides(&"_net_write_property")


const _WORK_HOOKS: PackedStringArray = ["_net_apply_input", "_net_simulate"]


## Lets [param work] do this behaviour's input and tick without a script call ([member net_work]), unless a script below the
## game's own [param file] ("ph_player_net.gd") overrides either method: then both stay script calls.
func use_net_work(work: Object, file: String) -> void:
	var stock := get_script() as Script
	while stock != null and stock.resource_path.get_file() != file:
		stock = stock.get_base_script()
	var direct := stock != null and not GSNativeHooks.overridden(self, stock, _WORK_HOOKS, "player input and tick")
	net_work = work if direct else null


## Whether a script down to [GSNetBehaviour] overrides [param method_name], or one is not a GDScript (it cannot be told).
func _overrides(method_name: StringName) -> bool:
	var script := get_script() as Script
	if script == null:
		return true
	var base := script
	while base != null and base.get_global_name() != &"GSNetBehaviour":
		if not base is GDScript:
			return true
		base = base.get_base_script()
	return base == null or _method_count(script, method_name) > _method_count(base, method_name)


static func _method_count(script: Script, method_name: StringName) -> int:
	var count := 0
	for method: Dictionary in script.get_script_method_list():
		if StringName(method["name"]) == method_name:
			count += 1
	return count


static func _native_hook_counts(script: Script) -> Array[int]:
	var counts: Array[int] = []
	counts.resize(_NATIVE_READ_HOOKS.size())
	for method: Dictionary in script.get_script_method_list():
		var at := _NATIVE_READ_HOOKS.find(StringName(method["name"]))
		if at >= 0:
			counts[at] += 1
	return counts


## Off only to measure (and to test) what the two shortcuts in [method _native_encode] save. Stored in the statics script.
static var native_encode_shortcuts: bool:
	get:
		return _Statics.native_encode_shortcuts
	set(value):
		_Statics.native_encode_shortcuts = value


## [param value] as declaration [param index] writes it, begun at each of the first
## [param pads] bits of a byte: [code][bytes, bits, ...][/code]. For a custom codec, or a value
## only GDScript converts; called on the main thread when the snapshot opens.
func _native_encode(index: int, value: Variant, pads: int) -> Array:
	var declaration := net_vars[index]
	# Nobody can be sent an owner-only property of an entity with no owner (a bot, an NPC):
	# [method GSNetVar.visible_to] is false for every peer, so the core never asks for these
	# bytes. Encoding them is a codec call at each of eight bit offsets per entity per snapshot.
	if _Statics.native_encode_shortcuts and declaration.audience == GSNetVar.Audience.OWNER and identity != null and identity.owner_peer_id <= 0:
		return []
	# The same value as the last snapshot's encodes to the same bytes (a codec is a function of the value and the bit it starts at): kept per declaration.
	var kept: Variant = _native_encoded.get(index)
	if _Statics.native_encode_shortcuts and kept != null and int(kept[1]) == pads and typeof(kept[0]) == typeof(value) and kept[0] == value:
		return kept[2]
	var out: Array = []
	for pad in pads:
		var writer := GSNetWriter.new(64)
		if pad > 0:
			writer.write_bits(0, pad)
		declaration.write(writer, value)
		out.append(writer.to_bytes())
		out.append(writer.bit_length() - pad)
	_native_encoded[index] = [value, pads, out]
	return out
