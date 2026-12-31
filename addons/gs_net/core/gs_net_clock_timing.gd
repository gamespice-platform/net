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


## Ticks of correction currently applied, for diagnostics.
func drift_percent() -> float:
	return (_drift_scale - 1.0) * 100.0
