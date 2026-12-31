@tool
extends "gs_net_behaviour_native.gd"

## The receiving half of [GSNetBehaviour]: a snapshot's state read and applied, change handlers fired, a rewind
## restored, and a remote entity carried forward from what the server last said.


## Writes a property. Override to validate or to trigger side effects.
func _net_write_property(property: StringName, value: Variant) -> void:
	set(property, value)
