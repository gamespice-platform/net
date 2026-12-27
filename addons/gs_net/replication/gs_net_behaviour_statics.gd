extends RefCounted
## The statics of the [GSNetBehaviour] chain, held outside it: a static var read by an instance method of a subclassed
## base script keeps the whole loaded script graph alive at exit (Godot 4.7). Keys are script ids, never Scripts.

## Script id -> whether [method GSNetBehaviour._native_direct_reads] holds for it.
static var by_script_id: Dictionary = {}
## Script id -> whether it defines [code]_net_simulate[/code] over [GSNetBehaviour]'s empty one.
static var simulates: Dictionary[int, bool] = {}
## Script id -> whether it defines [code]can_simulate[/code] over [GSNetIdentity]'s own.
static var asks_simulate: Dictionary[int, bool] = {}
## Backs [member GSNetBehaviour.native_encode_shortcuts].
static var native_encode_shortcuts := true
## Moves when any behaviour's declarations or any entity's behaviours are collected again: what a native copy of them compares.
static var layout_version := 0
## Moves when any [member GSNetIdentity.predicted] changes: what [method GSNetRegistry.predicted] keeps its list by.
static var predicted_version := 0
