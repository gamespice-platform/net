class_name GSNetPacket
extends GSSimNetPacket

## Batches messages into packets, and takes them apart again. [b]Why batch at all.[/b] Every packet
## carries per-packet overhead — IP, UDP or TCP, the transport's own framing — somewhere between 28 and
## 60 bytes before a single byte of yours.

## Bytes of payload per packet before fragmenting.
const DEFAULT_MTU := 1200

## Header: a tick stamp and a message count.
const HEADER_TICK_BITS := 32
const HEADER_COUNT_BITS := 10

## The most messages one batch may carry.
const MAX_MESSAGES := (1 << HEADER_COUNT_BITS) - 1

## Fragment header: id, index, total.
const FRAGMENT_ID_BITS := 16
const FRAGMENT_INDEX_BITS := 8
const MAX_FRAGMENTS := (1 << FRAGMENT_INDEX_BITS) - 1


## Accumulates messages until flushed.
class Batch extends GSSimNetPacketBatch:
	var tick: int = 0
	var messages: Array[GSNetMessage] = []
	var _estimated_bytes: int = 0

	func _init(p_tick: int = 0) -> void:
		tick = p_tick

## Reassembles fragments into whole payloads. Holds partial sets until they complete or expire.
class Reassembler extends GSSimNetReassembler:
	## Seconds a partial fragment set is held.
	var timeout_sec: float = 5.0

	## Partial sets held at once, per peer. Beyond this the oldest is dropped.
	var max_pending: int = 64

	## fragment_id -> {total, received: {index: bytes}, at_ms}
	var _pending: Dictionary = {}

