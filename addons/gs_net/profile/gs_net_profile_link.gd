class_name GSNetProfileLink
extends GSSimNetProfileLink

## Carries GameSpice Core's [GSProfileRuntime] over a [GSNetManager]: requests up, rows down. Opt-in:
## [code]GSNetProfileLink.attach(manager, runtime)[/code] before the manager starts (message types
## seal on first use); then [method peer_joined] per peer, [method submit] a request, [member actor_of].

var _profile_result: Variant = GSResult
const CHANNEL := "profile"
const TYPE_REQUEST := &"profile.request"
const TYPE_ROW := &"profile.row"
const TYPE_REPLY := &"profile.reply"
## The server's peer id in Godot's multiplayer numbering.
const SERVER_PEER := 1
## Defaults for [member max_request_bytes] and [member max_row_bytes].
const MAX_REQUEST := 2048
const MAX_ROW := 8192

## Longest request body; it must fit a client payload (4096 by default). 0 = unlimited (up to
## the writer's runaway guard). Both ends must agree: the reader refuses a longer one.
static var max_request_bytes: int = MAX_REQUEST
## Longest row body, the server's own. 0 = unlimited. A longer row is not sent, with an error,
## rather than truncated into JSON the client cannot read.
static var max_row_bytes: int = MAX_ROW


## The wire bound for a [param setting] of 0 = unlimited.
static func wire_bound(setting: int) -> int:
	return setting if setting > 0 else GSNetWriter.MAX_BYTES

## A server's answer to the peer that made a request.
signal reply(ok: bool, text: String)

## [code](peer_id: int) -> Variant[/code]: who a peer is to the permission check (a uid for
## GameSpice Server's admins). Unset, the actor is the peer id.
var actor_of: Callable = Callable()
## The actor for a request made on the server itself (its console).
var local_actor: Variant = "server"

var manager: GSNetManager = null
var runtime: GSProfileRuntime = null


## Registers the three message types on [param manager] and routes [param runtime] through
## them. Returns null (and logs) when the registry refuses.
static func attach(manager_: GSNetManager, runtime_: GSProfileRuntime) -> GSNetProfileLink:
	var link := GSNetProfileLink.new()
	link.manager = manager_
	link.runtime = runtime_
	var msgs := manager_.messages
	var first := msgs.register(TYPE_REQUEST, RequestMessage, GSNetMessage.Delivery.RELIABLE, GSNetMessage.Direction.TO_SERVER, false)
	var second := msgs.register(TYPE_ROW, RowMessage, GSNetMessage.Delivery.RELIABLE, GSNetMessage.Direction.TO_CLIENT, false)
	var third := msgs.register(TYPE_REPLY, ReplyMessage, GSNetMessage.Delivery.RELIABLE, GSNetMessage.Direction.TO_CLIENT, false)
	for res in [first, second, third]:
		if not res.ok:
			GSLog.warn(CHANNEL, "profile link not attached", {"why": res.error.message})
			return null
	msgs.on(TYPE_REQUEST, link._on_request)
	msgs.on(TYPE_ROW, link._on_row)
	msgs.on(TYPE_REPLY, link._on_reply)
	if manager_.is_server:
		runtime_.broadcast = link._broadcast_row
		runtime_.send_to = link._send_row
	return link


## Breaks the link/runtime reference cycle; call when the connection is torn down.
func release() -> void:
	if runtime != null:
		runtime.broadcast = Callable()
		runtime.send_to = Callable()
	runtime = null
	manager = null


## Server: sends [param peer_id] every edited profile. Call after [method GSNetManager.add_peer].
func peer_joined(peer_id: int) -> void:
	runtime.send_snapshot(peer_id)


## The public decode API supplies the project's result class.
static func decode_body(body: String) -> GSResult:
	return GSSimNetProfileLink.decode_profile_body(body, GSResult)


class RequestMessage extends "gs_net_profile_message.gd":
	const _profile_tag := 1
	var _profile_link: Variant = GSNetProfileLink
	var body := ""


class RowMessage extends "gs_net_profile_message.gd":
	const _profile_tag := 2
	var _profile_link: Variant = GSNetProfileLink
	var body := ""


class ReplyMessage extends "gs_net_profile_message.gd":
	const _profile_tag := 3
	var ok := false
	var text := ""
