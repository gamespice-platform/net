@tool
extends "gs_net_manager_receive.gd"

## The acknowledgement half of [GSNetManager]: the tick a client acks, its wire form, and what the server does with one.


## The newest snapshot tick this client has applied in full. Client side.
##
## Zero until one has been. Send it with [method encode_ack]; hand it to [method receive_ack] there.
func ack_tick() -> int:
	return _applied_snapshot_tick


## The current acknowledgement as a payload. Client side.
##
## Not sent for you: this addon owns no client-to-server channel, so append it to the input packet you already send (four bytes) and give it to [method receive_ack_payload] on the server. Optional; without it an unconfirmed snapshot is assumed to have arrived once it ages out, and a dropped property is stranded until it changes. See [method receive_ack].
func encode_ack() -> PackedByteArray:
	var writer := GSNetWriter.new()
	writer.write_uint(_applied_snapshot_tick, 32)
	return writer.to_bytes()


## Records that a peer has applied every snapshot up to [param tick]. Server side. Snapshots are
## unreliable and carry only what changed; acknowledgements let the server re-send what a dropped
## packet lost.
# native-twin: GSSimNetReceive.ack_said
func receive_ack(peer_id: int, tick: int) -> GSResult:
	return _receive.ack_said(self, peer_id, tick, GSResult)


## Once per peer, on its first ack; [param window] is the ack window in ticks. Sends that aged out before it were
## assumed delivered, which a client still loading is not: it skips snapshots naming entities it has not been told of.
## Starts over once, so state that never changes again (health, alive) is re-sent.
# native-twin: GSSimNetGlue.first_ack
func _first_ack(peer_id: int, window: int) -> void:
	_glue.first_ack(self, GSLog, CHANNEL, peer_id, window)


## Decodes an acknowledgement produced by [method encode_ack]. Server side.
# native-twin: GSSimNetReceive.ack_payload
func receive_ack_payload(peer_id: int, payload: PackedByteArray) -> GSResult:
	return _receive.ack_payload(self, peer_id, payload, GSResult)


## Whether a peer's acknowledgements are arriving, so losses can be recovered.
func peer_acks_wired(peer_id: int) -> bool:
	return bool(_ack_wired.get(peer_id, false))
