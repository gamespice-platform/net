@tool
extends "gs_net_manager_send.gd"

## What gs-sim's [code]GSSimNetPackets[/code] and [code]GSSimNetFrame[/code] report back while a client reads a snapshot.


# native-twin: GSSimNetGlue.note_unknown_entity
func _note_unknown_entity(net_id: int) -> void:
	_glue.note_unknown_entity(GSLog, CHANNEL, net_id)


## A failure from GSSimNetReceive: a behaviour's own result, or [code][version mismatch, message, detail][/code].
# native-twin: GSSimNetGlue.failed_read
func _failed_read(failed: Variant) -> GSResult:
	return _glue.failed_read(stats, failed, GSResult, GSError.CODE_VERSION, GSError.CODE_PARSE)


## Sets when the next flush may run from what this one cost.
func _note_flush_cost(spent_usec: int) -> void:
	_receive.call(&"note_flush_cost", self, spent_usec, REPLAY_FREE_USEC, REPLAY_HOLD_MAX_USEC)  # perf-lint: allow dynamic_call one call a flush
