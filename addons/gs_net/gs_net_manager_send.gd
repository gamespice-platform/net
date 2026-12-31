@tool
extends "gs_net_manager_ledger.gd"

## Which peers get a snapshot this tick, built by gs-sim's [code]GSSimNetCore[/code].

## The snapshot core, made for the first snapshot unless a game installed its own.
# native-twin: GSSimNetGlue.core_for_snapshot
func _core_for_snapshot() -> Object:
	return _glue.core_for_snapshot(self)


## Installs a snapshot core a game made itself (the methods of [code]GSSimNetCore[/code]); [param core] null goes back
## to GameSpice Sim's own. [param note] is what [method describe_lines] shows. Each core keeps its own record of what
## every peer was sent, so a new one sends everything again.
func set_native_core(core: Object, note: String) -> void:
	_ledger_off()
	if core != _native:
		for identity: GSNetIdentity in registry.all():
			for behaviour: GSNetBehaviour in identity.behaviours:
				behaviour._native_core = null
	_native = core
	_native_note = note


## The snapshot core in use, or null before the first snapshot.
func native_core() -> Object:
	return _native


## Where the snapshot core came from, "" before the first snapshot.
func native_note() -> String:
	return _native_note

