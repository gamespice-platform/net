class_name GSNetStats
extends GSSimNetStats

## Counters for what the network is actually doing. [b]Netcode fails quietly.[/b] A game with a broken
## prediction model, a starving bandwidth budget or a client whose clock never synced still runs — it
## just feels bad, in ways players describe as "laggy" regardless of cause.

## Rolling window for rates, in seconds.
const WINDOW_SEC := 1.0

## Samples kept for percentile estimates.
const SAMPLE_CAPACITY := 128

var bytes_sent: int = 0
var bytes_received: int = 0
var packets_sent: int = 0
var packets_received: int = 0
var messages_sent: int = 0
var messages_received: int = 0

## Packets that failed to decode. Non-zero means a schema mismatch or corruption.
var decode_failures: int = 0

## Messages refused for arriving from the wrong side.
var direction_violations: int = 0

## Messages dropped by a rate limit.
var rate_limited: int = 0

## Snapshots that arrived out of order.
var out_of_order: int = 0

## Snapshots that never arrived, inferred from gaps in tick numbers.
var snapshots_lost: int = 0

## Snapshots that did arrive. The denominator [method loss_rate] needs. Separate from [member
## packets_received] because they do not count the same thing: a packet carries inputs, commands and
## acks as well as snapshots, and on a server it carries no snapshots at all.
var snapshots_received: int = 0

var _last_snapshot_tick: int = -1

## Ticks between two snapshots the sender meant to send, which is what a gap is measured in.
## [GSNetManager] sets it from [method GSNetConfig.ticks_per_snapshot] before every snapshot it
## notes.
var snapshot_interval_ticks: int = 1

## Rolling rates.
var bytes_sent_per_sec: float = 0.0
var bytes_received_per_sec: float = 0.0
var packets_sent_per_sec: float = 0.0

var _window_started_ms: int = 0
var _window_bytes_sent: int = 0
var _window_bytes_received: int = 0
var _window_packets_sent: int = 0

## Round-trip samples, for percentiles.
var _rtt_samples: Array[float] = []


## Added to the clock the window is measured on, in ms: a test moves time forward by raising it instead of waiting.
var clock_skew_ms: int = 0


func _now_ms() -> int:
	return Time.get_ticks_msec() + clock_skew_ms


func _init() -> void:
	_window_started_ms = _now_ms()


func reset() -> void:
	bytes_sent = 0
	bytes_received = 0
	packets_sent = 0
	packets_received = 0
	messages_sent = 0
	messages_received = 0
	decode_failures = 0
	direction_violations = 0
	rate_limited = 0
	out_of_order = 0
	snapshots_lost = 0
	snapshots_received = 0
	_last_snapshot_tick = -1
	_rtt_samples.clear()
	_window_bytes_sent = 0
	_window_bytes_received = 0
	_window_packets_sent = 0
	_window_started_ms = _now_ms()


func describe() -> Dictionary:
	return {
		"sent": GSPaths.format_bytes(bytes_sent),
		"received": GSPaths.format_bytes(bytes_received),
		"send_rate": "%s/s" % GSPaths.format_bytes(int(bytes_sent_per_sec)),
		"recv_rate": "%s/s" % GSPaths.format_bytes(int(bytes_received_per_sec)),
		"packets_sent": packets_sent,
		"packets_per_sec": int(packets_sent_per_sec),
		"avg_packet": "%.0f B" % average_packet_bytes(),
		"messages_sent": messages_sent,
		"rtt_p50": int(rtt_percentile(0.5)),
		"rtt_p95": int(rtt_percentile(0.95)),
		"loss": "%.1f%%" % (loss_rate() * 100.0),
		"lost_snapshots": snapshots_lost,
		"snapshots_received": snapshots_received,
		"out_of_order": out_of_order,
		"decode_failures": decode_failures,
		"direction_violations": direction_violations,
		"rate_limited": rate_limited,
	}


func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()
	var d := describe()
	var keys := d.keys()
	keys.sort()

	for key in keys:
		out.append("%-22s %s" % [str(key), str(d[key])])

	# Called out because they are the ones that are always a bug rather than a
	# condition — a healthy connection has zero of both, at any latency.
	if decode_failures > 0:
		out.append("")
		out.append("decode failures are non-zero: the peers' message schemas differ")
	if direction_violations > 0:
		out.append("direction violations are non-zero: a peer sent a message it may not send")

	return out
