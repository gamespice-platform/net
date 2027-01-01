class_name GSNetMessageRegistry
extends GSSimNetMessageRegistry

## Maps message types to wire ids, and routes decoded messages to handlers. [b]The extension point most
## games touch first.[/b] Register your own message classes and they are batched, prioritised,
## direction-checked and dispatched exactly like the built-in ones.

var _registry_result: Script = GSResult
var _registry_messages: Array[GSNetMessage] = []
var _registry_writer: Script = GSNetWriter
var _registry_log: Script = GSLog

var _reader_type: Script = GSNetReader

const CHANNEL := "net.msg"

## Wire ids are 32 bits: the first four bytes of the type name's SHA-256.
const ID_BITS := 32

## The id that carries a peer's schema table rather than a message. No name can hash to it
## and be registered; see [method register].
const SCHEMA_ID := 0

## Types per registry. Unrelated to the id width now; a bound on a table a peer sends us.
const MAX_TYPES := 4096

## A type name on the wire, in a schema table.
const MAX_NAME_BYTES := 128

## Body length in bits, bounded before anything is sliced: a varint claiming four billion
## bits must not cause an allocation.
const MAX_BODY_BITS := 1 << 24

## Unknown message ids remembered (and logged) per peer. Past it they are still counted in [member skipped].
const SKIPPED_NOTED_MAX := 64

## Wire features beyond the messages, as bits of one varint appended to the schema table.
const FEATURE_UNCHANGED_RUNS := 1

## [constant FEATURE_INPUT_LEAD]: snapshots may end with how early this client's commands are
## reaching the server, which its clock steers by (see
## [code]docs/timelines.md#the-input-lead-the-server-reports[/code]).
const FEATURE_INPUT_LEAD := 2

## What this end announces. Every feature this build reads, by default; a test that wants to
## be an older peer clears it before the table is sent.
var features: int = FEATURE_UNCHANGED_RUNS | FEATURE_INPUT_LEAD

## A peer's schema table arrived and was compatible.
signal peer_adopted(peer_id: int)

## A peer's schema table arrived and cannot work with this one. [param error] is
## CODE_VERSION, with a message a player can read and the types in the detail.
signal peer_refused(peer_id: int, error: GSError)

## name -> {id, script, delivery, direction, handler, priority, required}
var _by_name: Dictionary = {}

## id -> name.
var _by_id: Dictionary = {}

var _sealed: bool = false
var _schema_hash: String = ""

## peer_id -> {"names": {name: {required, direction, delivery}}, "blocked": {id: true}}
var _peers: Dictionary = {}

## Rises whenever a peer's announced schema is taken or forgotten, so [method peer_supports] may answer otherwise.
var peers_version: int = 0

## peer_id -> GSError, for a peer whose table was refused. Nothing it sends is decoded.
var _refused: Dictionary = {}

## Messages skipped because this end did not have their type -- the unknown traffic a
## peer one build ahead sends. Counted rather than logged each time, and logged once per
## id per peer at DEBUG, for the first [constant SKIPPED_NOTED_MAX] ids of a peer.
var skipped: int = 0

## peer_id -> {id: true}, the skipped ids already logged. An id is 32 bits the peer chose, so it is bounded.
var _skipped_noted: Dictionary = {}


## Registers a message type. [param script] must extend [GSNetMessage].
func register(
	type_name: StringName,
	script: GDScript,
	delivery: GSNetMessage.Delivery = GSNetMessage.Delivery.RELIABLE,
	direction: GSNetMessage.Direction = GSNetMessage.Direction.BOTH,
	required: bool = true
) -> GSResult:
	if _sealed:
		return GSResult.fail(
			GSError.CODE_STATE,
			"The message registry is sealed.",
			"register every type before connecting; a type added after the schema was "
			+ "sent to peers is one they were told this end does not have"
		)

	if type_name == &"":
		return GSResult.fail(
			GSError.CODE_INVALID, "A message type needs a name."
		)

	if String(type_name).to_utf8_buffer().size() > MAX_NAME_BYTES:
		return GSResult.fail(
			GSError.CODE_INVALID,
			"Message type name '%s' is too long." % type_name,
			"%d bytes at most" % MAX_NAME_BYTES
		)

	if _by_name.has(type_name):
		return GSResult.fail(
			GSError.CODE_STATE,
			"Message type '%s' is already registered." % type_name
		)

	if _by_name.size() >= MAX_TYPES:
		return GSResult.fail(
			GSError.CODE_STATE,
			"Too many message types (limit %d)." % MAX_TYPES
		)

	var id := wire_id_for(type_name)

	# Four billion ids and a few dozen names: a collision is not going to happen by
	# chance, and if it does it must be a refusal at startup, where somebody can rename
	# one of them, rather than two types silently decoding as each other.
	if id == SCHEMA_ID or _by_id.has(id):
		return GSResult.fail(
			GSError.CODE_CONFLICT,
			"Message type '%s' collides with another type's wire id." % type_name,
			"id %d is %s; rename one of them" % [
				id, "reserved for the schema table" if id == SCHEMA_ID else "'%s'" % _by_id[id]
			]
		)

	# Instantiating once at registration proves the script is usable and that its
	# declared name matches, rather than discovering it on the first send.
	var probe: Variant = script.new()
	if not (probe is GSNetMessage):
		return GSResult.fail(
			GSError.CODE_INVALID,
			"'%s' must extend GSNetMessage." % type_name
		)

	var declared: StringName = (probe as GSNetMessage).call(&"_type_name")
	if declared != type_name:
		return GSResult.fail(
			GSError.CODE_INVALID,
			"Message name mismatch.",
			"registered as '%s' but _type_name() returns '%s'"
				% [type_name, declared]
		)

	_by_name[type_name] = {
		"id": id,
		"script": script,
		"delivery": delivery,
		"direction": direction,
		"handler": Callable(),
		"priority": 0,
		"required": required,
	}
	_by_id[id] = type_name

	_schema_hash = ""
	return GSResult.success(type_name)


## Types said to have no handler, by name.
var _warned_missing: Dictionary = {}


func describe_lines() -> PackedStringArray:
	if not _sealed:
		seal()

	var out := PackedStringArray()
	out.append("schema %s (%d types, %d required, %d skipped)" % [
		schema_hash().substr(0, 16), _by_name.size(), required_names().size(), skipped
	])

	for name in type_names():
		var entry: Dictionary = _by_name[StringName(name)]
		out.append("  %08x %-28s %-18s %-10s %-8s %s" % [
			int(entry["id"]),
			name,
			GSNetMessage.Delivery.keys()[entry["delivery"]],
			GSNetMessage.Direction.keys()[entry["direction"]],
			"required" if bool(entry["required"]) else "optional",
			"handled" if (entry["handler"] as Callable).is_valid() else "-",
		])

	for peer_id in _peers.keys():
		out.append("  peer %d: %d types%s" % [
			int(peer_id),
			(_peers[peer_id]["names"] as Dictionary).size(),
			", REFUSED: %s" % (_refused[peer_id] as GSError).message if _refused.has(peer_id) else "",
		])

	return out
