class_name GSNetReader
extends RefCounted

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

## GameSpice Sim's [code]GSSimNetBits.unpack[/code] reads a whole body in one call for [method read_fields] when its library is loaded; false
## or no library: the script reads. The same values either way.
static var native_unpack := true
static var _unpacker: Object = null

var _bytes: PackedByteArray
var _bit_pos: int = 0

## Set when a read ran past the end of the buffer. Sticky: once true it stays true, so a single check
## after decoding covers every field.
var exhausted: bool = false

## Where reading stops, in bits. The whole buffer unless [method limit_bits] set less.
var _end_bits: int = -1

## [method read_float32]'s four bytes, sized on first use.
var _f32 := PackedByteArray()


func _init(data: PackedByteArray) -> void:
	_bytes = data


## Stops reading at [param bits], however much more the buffer holds. [b]A message body is framed in
## BITS, not bytes, and this is why.[/b] A body a newer sender wrote can end mid-byte, and the padding
## to the byte boundary is zeroes that look exactly like a one-bit field set to false.
func limit_bits(bits: int) -> void:
	_end_bits = clampi(bits, 0, _bytes.size() << 3)


func _end() -> int:
	return (_bytes.size() << 3) if _end_bits < 0 else _end_bits


## Reads [param bits] bits. Returns 0 and sets [member exhausted] past the end.
func read_bits(bits: int) -> int:
	if bits <= 0 or bits > 64:
		push_error("GSNetReader.read_bits: bits must be 1..64, got %d" % bits)
		return 0

	# Once exhausted, every subsequent read returns zero rather than resuming from whatever bits happen
	# to remain.
	if exhausted:
		return 0

	var pos := _bit_pos
	if pos + bits > (_end_bits if _end_bits >= 0 else _bytes.size() << 3):
		exhausted = true
		return 0

	# The field's bytes gathered into one int and shifted down once, not a masked chunk per byte (that loop was most of the script reader's
	# cost at thousands of fields a frame). Fits whenever field plus offset span at most 8 bytes: every field but a 57..64-bit one at an odd
	# offset. An arithmetic shift of a top byte >= 0x80 fills bits the mask drops.
	var offset := pos & 7
	if offset + bits <= 64:
		var index := pos >> 3
		var acc := 0
		var shift := 0
		while shift < offset + bits:
			acc |= _bytes[index] << shift
			index += 1
			shift += 8
		_bit_pos = pos + bits
		if bits >= 64:
			return acc
		return (acc >> offset) & ((1 << bits) - 1)

	var result := 0
	var written := 0
	var remaining := bits

	while remaining > 0:
		var byte_index := _bit_pos >> 3
		var bit_offset := _bit_pos & 7
		var take := mini(8 - bit_offset, remaining)

		var chunk := (_bytes[byte_index] >> bit_offset) & _mask(take)
		result |= chunk << written

		written += take
		_bit_pos += take
		remaining -= take

	return result


func read_bool() -> bool:
	return read_bits(1) == 1


func read_uint(bits: int = 32) -> int:
	return read_bits(bits)


## Reads a signed integer, sign-extending from [param bits].
func read_int(bits: int = 32) -> int:
	var raw := read_bits(bits)
	if bits >= 64:
		return raw

	# Sign-extend: if the top bit of the field is set, the value is negative.
	var sign_bit := 1 << (bits - 1)
	if raw & sign_bit:
		return raw - (1 << bits)
	return raw


## Reads a varint. Bounded at ten groups — enough for any 64-bit value — so a buffer of 0xFF bytes
## cannot spin this forever.
func read_varint() -> int:
	var result := 0
	var shift := 0

	for _i in range(10):
		var group := read_bits(8)
		if exhausted:
			return 0

		result |= (group & 0x7F) << shift

		if (group & 0x80) == 0:
			return result

		shift += 7

	# Ten continuation bytes means the encoding is malformed.
	exhausted = true
	return 0


func read_svarint() -> int:
	var raw := read_varint()
	return (raw >> 1) ^ -(raw & 1)


func read_float_range(min_value: float, max_value: float, bits: int) -> float:
	if max_value <= min_value:
		push_error("GSNetReader.read_float_range: max must exceed min")
		return min_value

	var quantised := read_bits(bits)
	var normalised := float(quantised) / float(_mask(bits))
	return min_value + normalised * (max_value - min_value)


func read_float_step(
	min_value: float,
	max_value: float,
	step: float
) -> float:
	return read_float_range(
		min_value,
		max_value,
		_bits_for_step(min_value, max_value, step)
	)


func read_angle(bits: int = 9) -> float:
	var quantised := read_bits(bits)
	return float(quantised) / float((1 << bits) - 1) * 360.0


func read_float32() -> float:
	# One 32-bit read into a kept scratch buffer when the whole value is there; a truncated one
	# keeps the byte-at-a-time read, so the position it leaves is what it always was.
	if not exhausted and _bit_pos + 32 <= _end():
		if _f32.is_empty():
			_f32.resize(4)
		_f32.encode_u32(0, read_bits(32))
		return _f32.decode_float(0)
	var buffer := PackedByteArray()
	buffer.resize(4)
	for i in range(4):
		buffer[i] = read_bits(8)
	if exhausted:
		return 0.0
	return buffer.decode_float(0)


func read_vector2_range(
	min_value: float,
	max_value: float,
	bits: int
) -> Vector2:
	var x := read_float_range(min_value, max_value, bits)
	var y := read_float_range(min_value, max_value, bits)
	return Vector2(x, y)


func read_vector3_range(
	min_value: float,
	max_value: float,
	bits: int
) -> Vector3:
	var x := read_float_range(min_value, max_value, bits)
	var y := read_float_range(min_value, max_value, bits)
	var z := read_float_range(min_value, max_value, bits)
	return Vector3(x, y, z)


func read_vector3_step(
	min_value: float,
	max_value: float,
	step: float
) -> Vector3:
	var bits := _bits_for_step(min_value, max_value, step)
	return read_vector3_range(min_value, max_value, bits)


func read_direction(bits: int = 12) -> Vector3:
	var polar := read_float_range(0.0, PI, bits)
	var azimuth := read_float_range(-PI, PI, bits)

	var sin_polar := sin(polar)
	return Vector3(
		sin_polar * cos(azimuth),
		cos(polar),
		sin_polar * sin(azimuth)
	)


## Reads a smallest-three quaternion. The dropped component is recovered from the unit-length
## constraint.
func read_quaternion(bits: int = 9) -> Quaternion:
	var largest := read_bits(2)

	const LIMIT := 0.7071067811865476

	# A Vector4 (x, y, z, w) rather than an Array: a value type, so no array is built per read.
	# Quaternion itself cannot be indexed by int in GDScript.
	var values := Vector4.ZERO
	var sum_squares := 0.0

	for i in range(4):
		if i == largest:
			continue
		var value := read_float_range(-LIMIT, LIMIT, bits)
		values[i] = value
		sum_squares += value * value

	values[largest] = sqrt(maxf(0.0, 1.0 - sum_squares))

	var q := Quaternion(values.x, values.y, values.z, values.w)

	# A quaternion that arrived as noise can still be zero-length; normalizing that
	# is NaN, so fall back to identity rather than poisoning the scene.
	if not q.is_finite() or q.length_squared() < 0.0001:
		return Quaternion.IDENTITY

	return q.normalized()


func read_transform(
	min_value: float,
	max_value: float,
	position_bits: int = 16,
	rotation_bits: int = 9
) -> Transform3D:
	var origin := read_vector3_range(min_value, max_value, position_bits)
	var rotation := read_quaternion(rotation_bits)
	return Transform3D(Basis(rotation), origin)


## Reads a length-prefixed byte array. [param max_bytes] is checked against the prefix [b]before[/b]
## allocating.
func read_bytes(max_bytes: int = 1 << 20) -> PackedByteArray:
	var length := read_varint()

	if exhausted:
		return PackedByteArray()

	if length < 0 or length > max_bytes:
		exhausted = true
		return PackedByteArray()

	align()

	var start := _bit_pos >> 3
	if (start + length) << 3 > _end():
		exhausted = true
		return PackedByteArray()

	var out := _bytes.slice(start, start + length)
	_bit_pos = (start + length) << 3
	return out


func read_string(max_bytes: int = 1024) -> String:
	var raw := read_bytes(max_bytes)
	if exhausted:
		return ""
	return raw.get_string_from_utf8()


func align() -> void:
	var remainder := _bit_pos & 7
	if remainder != 0:
		_bit_pos += 8 - remainder


func bit_position() -> int:
	return _bit_pos


func bits_remaining() -> int:
	return maxi(0, _end() - _bit_pos)


func bytes_remaining() -> int:
	return bits_remaining() >> 3


## A reader over the next [param bits] bits, byte-aligned first, and this one moved past them. Null,
## with [member exhausted] set, when fewer are there.
func take_bits(bits: int) -> GSNetReader:
	align()
	if exhausted or bits < 0 or bits > bits_remaining():
		exhausted = true
		return null
	var start := _bit_pos >> 3
	var count := (bits + 7) >> 3
	var sub := GSNetReader.new(_bytes.slice(start, start + count))
	sub.limit_bits(bits)
	_bit_pos = (start + count) << 3
	return sub


## Whether the writer sent anything past this point. The guard for a field appended to a message after
## it first shipped: read it only `if reader.has_more()`, and a message from a sender that predates the
## field keeps the field's declared default instead of reading zero.
func has_more() -> bool:
	return bits_remaining() > 0


func at_end() -> bool:
	# Trailing padding to the byte boundary is normal, so fewer than 8 bits left
	# counts as the end rather than as a truncated field.
	return bits_remaining() < 8


func seek_bits(position: int) -> void:
	_bit_pos = clampi(position, 0, _end())


func reset() -> void:
	_bit_pos = 0
	exhausted = false


## True when the buffer decoded without running off the end.
##
## The single check a message decoder makes before trusting anything it read.
func ok() -> bool:
	return not exhausted


## A whole message body read by its layout in one native call: [param layout] is rows of [code](kind, bits, min, max)[/code] ([enum Field]) and
## [param names] has one name per row (empty: read, not kept). The fields by name, plus [code]ok[/code]; when that is false the rest is not to be
## trusted and may be missing. Keep both as constants of the message.
func read_fields(layout: PackedFloat64Array, names: PackedStringArray) -> Dictionary:  # perf-lint: allow untyped_array fields of mixed types
	if exhausted:
		return {"ok": false}
	if _unpacker == null:
		_unpacker = ClassDB.instantiate(&"GSSimNetBits")
	# One call per message in place of one per field.
	var read := _unpacker.call(&"unpack", _bytes, _bit_pos, _end_bits, layout, names) as Dictionary  # perf-lint: allow dynamic_call
	if read.is_empty():
		push_error("GSNetReader.read_fields: gs-sim does not know this layout (%d rows, %d names)" % [layout.size() >> 2, names.size()])
		exhausted = true
		return {"ok": false}
	_bit_pos = read["bit_pos"]
	read.erase("bit_pos")
	exhausted = not read["ok"]
	return read


static func _mask(bits: int) -> int:
	if bits >= 64:
		return -1
	return (1 << bits) - 1


static func _bits_for_step(min_value: float, max_value: float, step: float) -> int:
	if step <= 0.0 or max_value <= min_value:
		return 32
	var steps := int(ceilf((max_value - min_value) / step)) + 1
	var bits := 1
	while (1 << bits) < steps and bits < 63:
		bits += 1
	return clampi(bits, 1, 32)
