@tool
extends "gs_net_manager_ledger.gd"

## Which peers get a snapshot this tick, built by gs-sim's [code]GSSimNetCore[/code].

## Builds and sends a snapshot to every peer, filtered and prioritised per peer.
## [param phase] and [param period]: only the peers whose id falls on this phase, when
## snapshots are staggered ([member GSNetConfig.stagger_snapshots]); -1 is every peer.
# native-twin: GSSimNetFrame.send_snapshots
func _send_snapshots(
	tick: int, identities: Array[GSNetIdentity], phase: int = -1, period: int = 1
) -> void:
	_net_frame.send_snapshots(self, tick, identities, phase, period, GSNetIdentity.Authority.SHARED)


## Every due peer sent the entities its interest strategy ranked, for a strategy a game replaced. Returns how many.
# native-twin: GSSimNetGlue.send_ranked
func _send_ranked(
	core: Object, identities: Array[GSNetIdentity], phase: int, period: int, context: Variant
) -> int:
	return _glue.send_ranked(self, core, identities, phase, period, context, GSNetInput.Buffer.LEAD_NONE,
		GSNetMessageRegistry.FEATURE_INPUT_LEAD, GSNetMessageRegistry.FEATURE_UNCHANGED_RUNS,
		GSNetCostProbe, GSNetCostProbe.OUT, GSNetMessage.Delivery.UNRELIABLE)


## The threads the core builds this snapshot on; 0 is the calling one.
func _snapshot_workers() -> int:
	if config.snapshot_workers == 0 or not GSParallel.available():
		return 0
	return GSParallel.resolve_workers(config.snapshot_workers)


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

