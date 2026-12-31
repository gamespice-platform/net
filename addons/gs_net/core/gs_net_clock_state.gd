extends GSSimNetClockHost

## The constants and state of [GSNetClock], kept in a base so the file with the logic stays
## readable. Nothing here is used on its own.

const CHANNEL := "net.clock"

## A setting changed since the library was handed them (gs_net_clock_native.gd).
var _native_stale := false

## Error beyond which the clock gives up on smoothing and snaps, in SECONDS: a suspended client
## (a sleeping phone, an alt-tabbed tab) is a different session. A duration, not a tick count,
## or a 128-tick server snapped on a half-second hitch and a snap discards everything predicted.
const SNAP_THRESHOLD_SECONDS := 1.0

## The most the input timeline speeds up to reach a lead the server reports, as a share of real time.
const LEAD_RAISE_RATE := 0.12

## Frames of snapshots all behind before the receive timeline goes back one tick.
const SETTLE_SAMPLES := 16

## Simulation rate in ticks per second.
var tick_rate: int = 60:
	set(value):
		tick_rate = value
		_native_stale = true

## Current simulation tick. Authoritative on the server, estimated on a client.
var tick: int = 0

## Whether this clock is the authority.
var is_authority: bool = false

## Extra ticks the input timeline runs ahead, on top of half the round trip, to absorb jitter
## (2 at 60 Hz lets a command arrive 33 ms late). Raising it costs latency, lowering it costs
## discarded commands. [member adaptive_margin] tunes it from observed jitter.
var input_margin_ticks: int = 2:
	set(value):
		input_margin_ticks = value
		_native_stale = true

## Adjust [member input_margin_ticks] from measured jitter.
var adaptive_margin: bool = true:
	set(value):
		adaptive_margin = value
		_native_stale = true

## Fractional time carried between frames.
var _accumulator: float = 0.0

## Scale applied to tick duration while correcting drift. 1.0 is no correction.
var _drift_scale: float = 1.0

## Ticks the drawing is behind (+) or ahead (-) of where one tick per physics frame would put
## it, after physics frames that ran no tick or two. See [method render_alpha].
var _slip: float = 0.0

## Ticks the receive timeline moved by re-anchoring (not by advancing) that the drawing has
## not followed yet, negative when it moved forward. See [method receive_slip].
var _receive_slip: float = 0.0

## How fast the drawing follows a re-anchored receive timeline: ticks of slip taken up per
## tick of time. 0.2 is the interpolation buffer's own [code]GROW_RATE[/code]: everything
## remote runs at 80% or 120% speed for a moment instead of jumping.
const RECEIVE_RECOVERY := 0.2

## How fast a slip is taken up, in ticks per tick of time: twice the most drift can make
## (5%) so slips never pile up, and slow enough to read as a slight
## change of speed rather than a one-tick jump.
const SLIP_RECOVERY := 0.1

## How fast slips are taken up now: [constant SLIP_RECOVERY], or twice what the drift makes while
## faster than 5% (a lead raise, up to [constant LEAD_RAISE_RATE]). Slower,
## they pile up to the clamp and the tick past it is drawn as a jump.
var _slip_recovery: float = SLIP_RECOVERY

## The newest snapshot tick as the quickest recent arrivals place it, advanced locally: the RECEIVE
## timeline. It must advance between samples (or [method render_tick] steps at the snapshot rate)
## and follow the quickest arrivals only: a late sample moves nothing, [constant SETTLE_SAMPLES] of them take it back one tick.
var _received_tick: int = 0

var _rtt_ms: float = 0.0
var _jitter_ms: float = 0.0
## How late snapshots arrive against the quickest so far, in ms, smoothed: the spread the round trip cannot show (the transport's own is smoothed, near 0 under any jitter).
var _arrival_jitter_ms: float = 0.0
var _synced: bool = false

var _snap_count: int = 0
var _catch_up_count: int = 0

# Once the server says how early this client's commands reach it ([method note_input_lead]),
# the input timeline is steered by that, not by the round trip. See
# docs/timelines.md#the-input-lead-the-server-reports.

## How early (ticks) a command should reach the server, at the worst arrival of the few
## seconds. [code]GSNetConfig.input_lead_slack_ticks[/code].
var lead_slack_ticks: int = 2:
	set(value):
		lead_slack_ticks = value
		_native_stale = true

## Local time, in the server's ticks: what [method advance] has been handed at this clock's rate
## times the server's [member _pace], never scaled by the drift and including the ticks a stall
## dropped.
var _local_ticks: float = 0.0

## The share of [member tick_rate] the server has been holding (one that cannot simulate a tick in time runs fewer), as the quickest
## snapshot arrivals measure it; 1.0 while nominal. Local time and both timelines run at it: at nominal against a slower server the
## input lead and receive timeline run away until the clock snaps, and every reconcile replays the whole lead.
var _pace: float = 1.0

## On (the default): the pace is the median slope between window quickests well apart over
## the last few windows, and an anchor inside a session keeps it. Off: the median of three window-to-window
## gains, nominal again at every anchor. Why (a stall skews neighbouring windows): docs/timelines.md. A game binds a cvar.
var pace_hold: bool = true:
	set(value):
		pace_hold = value
		_native_stale = true

var _lead_target: float = 0.0

## Whether a report has come: from then on the lead is the server's, not the round trip's.
var _lead_live: bool = false

var _lead_reports: int = 0
var _lead_late_reports: int = 0
var _last_arrival_lead: int = 0
var _floor_count: int = 0

# The engine runs at most `max_physics_steps_per_frame` physics steps a frame and drops the
# time past that without a word, so a clock handed only the step's delta never sees it. See
# docs/timelines.md#time-the-engine-drops.

## Credit the time the engine drops to local time and both timelines, measured from the wall clock
## at a frame's first physics step ([method note_engine_frame]) and before each snapshot is read
## ([method note_engine_time]), at time scale 1. A test driving time by hand clears it.
var follow_engine_time: bool = true

var _lost_seconds: float = 0.0
var _lost_count: int = 0
var _rtt_rejected: int = 0
