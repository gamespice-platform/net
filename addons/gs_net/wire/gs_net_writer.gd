class_name GSNetWriter
extends GSSimNetWriter

## Bit-level writer with quantisation. The bottom of the wire format. [b]Why bits rather than
## bytes.[/b] A player's state at 30 Hz for 64 players is roughly 2000 messages a second.

## Ceiling on a single buffer, as a guard against a runaway loop producing a
## multi-gigabyte allocation before anything notices.
const MAX_BYTES := 1 << 22


func _init(reserve_bytes: int = 256) -> void:
	reserve(reserve_bytes)


## A reader positioned at the start of what was written.
func to_reader() -> GSNetReader:
	return GSNetReader.new(to_bytes())
