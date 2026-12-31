@tool
class_name GSNetVar
extends GSSimNetVar

## A declaration that one property is replicated, and how.

## Built-in wire representations. [constant Type.CUSTOM] escapes to your own codec.
enum Type {
	BOOL,
	## Unsigned integer. Width from [member bit_width].
	UINT,
	## Signed integer. Width from [member bit_width].
	INT,
	## Variable-length integer. Small values cost one byte.
	VARINT,
	## Full 32-bit float. Use a quantised type where the range is known.
	FLOAT,
	## Float quantised into [member min_value]..[member max_value].
	FLOAT_RANGE,
	## Vector3 on the world position grid, from the config.
	VECTOR3_POSITION,
	## Vector3 quantised as a velocity, from the config.
	VECTOR3_VELOCITY,
	## Vector3 quantised into [member min_value]..[member max_value] per axis.
	VECTOR3_RANGE,
	## Unit-length direction, as two angles.
	DIRECTION,
	## Rotation, smallest-three encoded.
	QUATERNION,
	## Angle in degrees, wrapped. Width from [member bit_width].
	ANGLE,
	## UTF-8 string, length-prefixed.
	STRING,
	## Raw bytes, length-prefixed.
	BYTES,
	## Your own codec. See [method codec].
	CUSTOM,
	## A [PackedFloat32Array] of exactly [member length] floats, each sent whole (32 bits): a
	## flag bit (1 when the array has [member length] entries), then the floats. Any other value
	## sends the flag alone and reads back as an empty array. See [method of_length].
	PACKED_FLOAT32,
}

## Who receives a property.
enum Audience {
	## Everyone who can see the entity at all.
	EVERYONE,
	## Only the client that owns it. For state a player needs and opponents must not have: exact ammo,
	## cooldowns, whether an ability is off cooldown.
	OWNER,
	## Everyone except the owner.
	##
	## For state the owner already predicts locally and would only be corrected by.
	OBSERVERS,
}

## The property name on the behaviour.
@export var property: StringName = &""

@export var type: Type = Type.FLOAT

@export var audience: Audience = Audience.EVERYONE

## Bit width for the integer and angle types.
@export_range(1, 64, 1) var bit_width: int = 32

## Range for the quantised types.
@export var min_value: float = -1.0
@export var max_value: float = 1.0

## Interpolate between snapshots on receiving clients. Right for anything continuous — position,
## rotation, a health bar that should slide.
@export var interpolate: bool = false

## Send at most this many times per second. 0 uses the snapshot rate. For state that changes constantly
## but does not need to arrive constantly — a score, a stamina bar.
@export_range(0.0, 240.0, 1.0) var max_rate: float = 0.0

## Send priority relative to other properties on the same entity. Consulted when a client's bandwidth
## budget cannot carry everything.
@export_range(0.0, 10.0, 0.1) var priority: float = 1.0

## Send once on spawn and only on change afterwards. For values that rarely change — a team, a name, a
## skin.
@export var on_spawn_only: bool = false

## Deadband: changes smaller than this are not sent. Suppresses the constant micro-updates floating-
## point drift produces.
@export var epsilon: float = 0.0

## Whether the owning client's simulation computes this property. False for state only the server
## writes (a score, a challenge's progress): a predicted entity takes the server's value as it arrives,
## and the comparison that lets [member GSNetConfig.skip_matching_replays] skip a replay ignores it.
@export var client_predicts: bool = true

## Entries in a [constant Type.PACKED_FLOAT32] array. See [method of_length].
@export var length: int = 0

## Called on a receiving client when the value changes.
##
## Signature: [code]func(old_value: Variant, new_value: Variant) -> void[/code].
var change_handler: Callable = Callable()

## Custom encoder. Signature: [code]func(writer: GSNetWriter, value: Variant) -> void[/code].
var write_fn: Callable = Callable()

## Custom decoder. Signature: [code]func(reader: GSNetReader) -> Variant[/code].
var read_fn: Callable = Callable()

## Resolved at registration from the owning manager's config.
var _config: GSNetConfig = null

# A custom codec may require the public script types for its arguments.
var _writer_type: Script = GSNetWriter
var _reader_type: Script = GSNetReader


static func make(p_property: StringName, p_type: Type) -> GSNetVar:
	var v := GSNetVar.new()
	v.property = p_property
	v.type = p_type
	return v


# Chained rather than positional because a property declaration reads as a
# sentence, and a call with nine optional arguments does not.

func bits(count: int) -> GSNetVar:
	bit_width = clampi(count, 1, 64)
	return self


func range_of(p_min: float, p_max: float) -> GSNetVar:
	min_value = p_min
	max_value = p_max
	return self


func interpolated(enabled: bool = true) -> GSNetVar:
	interpolate = enabled
	return self


func to_owner_only() -> GSNetVar:
	audience = Audience.OWNER
	return self


func to_observers_only() -> GSNetVar:
	audience = Audience.OBSERVERS
	return self


func at_most(times_per_second: float) -> GSNetVar:
	max_rate = times_per_second
	return self


func with_priority(value: float) -> GSNetVar:
	priority = value
	return self


func once() -> GSNetVar:
	on_spawn_only = true
	return self


func with_epsilon(value: float) -> GSNetVar:
	epsilon = value
	return self


## See [member client_predicts]. Replication and the deadband are unchanged. (API 17.)
func server_driven() -> GSNetVar:
	client_predicts = false
	return self


func on_change(handler: Callable) -> GSNetVar:
	change_handler = handler
	return self


## Makes this a [constant Type.PACKED_FLOAT32] of [param count] floats. GameSpice Sim's snapshot codec
## writes and reads it natively.
func of_length(count: int) -> GSNetVar:
	if count < 0:
		push_error("GSNetVar '%s': of_length(%d) is negative." % [property, count])
		return self
	type = Type.PACKED_FLOAT32
	length = count
	return self


## Supplies a codec for [constant Type.CUSTOM]. The escape hatch that makes any type replicable.
func codec(writer_fn: Callable, reader_fn: Callable) -> GSNetVar:
	type = Type.CUSTOM
	write_fn = writer_fn
	read_fn = reader_fn
	return self


func bind_config(config: GSNetConfig) -> void:
	_config = config
