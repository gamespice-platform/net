extends "gs_net_clock_state.gd"

## The timing half of [GSNetClock]: tick reads, round-trip time, stalls and the lead and catch-up thresholds.


## How far behind its target the input timeline may fall before it jumps forward, in ticks.
##
## Within it a command still lands before its tick; past it every tick of smoothing is a command the server throws away. See [method sync_from_server].
func catch_up_threshold_ticks() -> int:
	return maxi(1, _target_lead() - one_way_ticks())


## [constant SNAP_THRESHOLD_SECONDS] in ticks, at this clock's rate.
##
## At least one tick, so an absurdly low rate still snaps on a different session.
func snap_threshold_ticks() -> int:
	return maxi(1, int(roundf(SNAP_THRESHOLD_SECONDS * float(tick_rate))))


## Ticks a packet spends in flight, one way. Half the measured round trip.
##
## Zero until an RTT sample arrives: right on loopback, dangerous elsewhere. See [method sync_from_server].
func one_way_ticks() -> int:
	return int(roundf((_rtt_ms * 0.5) / 1000.0 * float(tick_rate) * _pace))


## How far ahead of the estimated server tick the input timeline should run.
##
## The flight time is part of the lead, not just the margin ([method one_way_ticks]): a timeline only [member input_margin_ticks] ahead produces commands that land after their tick, are discarded as late, and read as a broken predictor.
func _target_lead() -> int:
	var margin := input_margin_ticks

	if adaptive_margin:
		# Cover the jitter as well as the mean. A connection whose latency varies by
		# 40 ms needs that much extra margin or a fifth of its commands arrive late.
		var jitter_ticks := int(ceilf(jitter_ms() / 1000.0 * float(tick_rate) * _pace))
		margin = maxi(margin, jitter_ticks + 1)

	return one_way_ticks() + margin


## Round trip samples held down because a stall explains them.
func rtt_rejected() -> int:
	return _rtt_rejected


## The tick this client believes the server is simulating right now: the receive
## timeline plus the flight time.
func server_tick() -> int:
	return _received_tick + one_way_ticks() if not is_authority else tick


## The newest snapshot tick this client expects to hold now, as the quickest recent arrivals place it.
##
## What the render timeline is measured back from: the newest that has ARRIVED, not the one the server is building. See [member _received_tick].
func received_tick() -> int:
	return _received_tick if not is_authority else tick


## The tick inputs are being generated for. Ahead of the server.
func input_tick() -> int:
	return tick


## The tick to render, given an interpolation delay in ticks: that far behind the newest snapshot held ([method received_tick]), not behind the server's tick.
##
## Counting from the server's tick spends the flight time waiting for a snapshot in flight, so most frames extrapolate. Never ahead of the receive timeline.
func render_tick(delay_ticks: int) -> int:
	return mini(received_tick() - delay_ticks, received_tick())


func rtt_ms() -> float:
	return _rtt_ms


## The larger of the round trip's spread and the snapshots' arrival spread.
func jitter_ms() -> float:
	return maxf(_jitter_ms, _arrival_jitter_ms)


func is_synced() -> bool:
	return is_authority or _synced


## Ticks of correction currently applied, for diagnostics.
func drift_percent() -> float:
	return (_drift_scale - 1.0) * 100.0


func seconds_to_ticks(seconds: float) -> int:
	return int(roundf(seconds * float(tick_rate)))


func ticks_to_seconds(ticks: int) -> float:
	return float(ticks) / float(tick_rate)
