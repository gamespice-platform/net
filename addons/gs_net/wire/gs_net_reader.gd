class_name GSNetReader
extends GSSimNetReader

## Reads what [GSNetWriter] wrote. Every method mirrors one there. [b]Reading is the untrusted
## side.[/b] Every buffer this touches came off the network, so it must survive being truncated,
## padded, or filled with noise without crashing or looping.

## The kinds of a [method read_fields] row, [code](kind, bits, min, max)[/code]: each is read by the method named here, and what a kind does
## not use is 0. The numbers are gs-sim's [code]fields.rs[/code]; append only.
enum Field {
	UINT, ## [method read_uint] of bits.
	BOOL, ## [method read_bool].
	VARINT, ## [method read_varint], plus min.
	SVARINT, ## [method read_svarint].
	FLOAT_RANGE, ## [method read_float_range].
	FLOAT32, ## [method read_float32].
	VEC3_RANGE, ## [method read_vector3_range].
	VEC3_F32, ## Three [method read_float32].
	STRING, ## [method read_string] of at most bits bytes.
	ANGLE, ## [method read_angle].
	QUATERNION, ## [method read_quaternion].
	OPTIONAL, ## Nothing: reading ends here, still ok, when fewer than bits bits are left.
	LIST, ## A varint count (over min is refused; 0: no limit), then the next bits rows for each item: an array of dictionaries.
	MAP, ## The same count, then the next two rows, key and value, for each pair: a dictionary.
	FLAG, ## [method read_bool]; when false the next bits rows were not written and are passed over. Not inside a LIST or MAP.
	VEC2_RANGE, ## [method read_vector2_range].
	WHEN, ## Nothing: the next bits rows were written only if the named UINT read min rows back shares a bit with max. Not inside a LIST, MAP or TUPLES.
	TUPLES, ## A varint count plus min (over max is refused; 0: no limit), then the next bits rows for each item: an array of arrays, a FLAG's own bit left out.
}

## The native reader holds the buffer, its bit limit and its sticky exhaustion flag.
func _init(data: PackedByteArray) -> void:
	_bytes = data


## Reads an aligned, separately bounded message body.
func take_bits(bits: int) -> GSNetReader:
	return take_body(bits) as GSNetReader
