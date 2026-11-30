extends RefCounted
## Per-script cache for [method GSNetBehaviour._native_direct_reads], keyed by script instance id.
## Lives outside the behaviour chain on purpose: a static var read by an instance method of a subclassed base script
## keeps the whole loaded script graph alive at exit (Godot 4.7), and an id key never holds a Script either.

static var by_script_id: Dictionary = {}
