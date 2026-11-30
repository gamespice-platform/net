extends RefCounted
## The statics of the [GSNetBehaviour] chain, held outside it: a static var read by an instance method of a subclassed
## base script keeps the whole loaded script graph alive at exit (Godot 4.7). Keys are script ids, never Scripts.

## Script id -> whether [method GSNetBehaviour._native_direct_reads] holds for it.
static var by_script_id: Dictionary = {}
## The reset value of the behaviour's signed set and fast pair: held by no caller, so is_same misses.
static var no_set: Array = []
## Backs [member GSNetBehaviour.native_encode_shortcuts].
static var native_encode_shortcuts := true
