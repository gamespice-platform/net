@tool
class_name GSNetMessage
extends GSSimNetMessage

## Base class for anything sent over the wire. Subclass it, declare a type name, and implement [method
## _write] / [method _read].

## How a message should be delivered. Maps onto transport channels and to what
## happens when the network drops a packet.
enum Delivery {
	## Must arrive, in order. Spawns, despawns, chat, commands. Costs a retransmit and head-of-line
	## blocking on loss, which is why state does not use it.
	RELIABLE,
	## May be dropped. State snapshots, positions, anything a newer packet supersedes. Resending a 100 ms
	## old position is worse than useless — the newer one is already on the way.
	UNRELIABLE,
	## Must arrive, order irrelevant. Independent events that do not sequence.
	RELIABLE_UNORDERED,
	## Only the newest matters; older queued copies are dropped before sending. For per-entity state where
	## a backlog means the sender is behind.
	UNRELIABLE_LATEST,
}

## Where a message may legitimately come from. Checked on receipt, before the handler runs.
enum Direction {
	## Server to client only. A client sending this is refused and logged.
	TO_CLIENT,
	## Client to server only.
	TO_SERVER,
	## Either way.
	BOTH,
}

## Filled in by the registry on decode: which peer sent it. 1 is the server in Godot's multiplayer
## numbering.
var sender_peer_id: int = 0

## Tick the message was created on, when the sender stamped one.
var tick: int = 0


## Stable identifier, namespaced. Yours should not start with [code]net.[/code].
var _message_result: Variant = GSResult
var _message_writer: Variant = GSNetWriter
var _message_reader: Variant = GSNetReader


func _to_string() -> String:
	return "%s(from %d)" % [call(&"_type_name"), sender_peer_id]
