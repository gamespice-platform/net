extends Node

## Probe: a hand-driven 66 Hz client clock against a server holding a share of its rate, and one
## that stalls. Prints the client's lead over the server per scenario.

func _ready() -> void:
	for p in [1.0, 0.75, 0.5, 0.36, 0.2, 0.07]:
		_run("pace %.2f" % p, p, 0.0, 0.0)
	_run("pace 0.5 + 5 s stall / 20 s", 0.5, 20.0, 5.0)
	_run("pace 0.3 + 15 s stall / 30 s", 0.3, 30.0, 15.0)
	get_tree().quit(0)


func _run(label: String, pace: float, period: float, stall: float) -> void:
	var rate := 66
	var clock := GSNetClock.new(rate)
	clock.follow_engine_time = false
	clock.sync_from_server(100, 20.0)
	var server_at := 100.0
	var lead_max := 0
	var lead_end := 0
	var frames := 60 * 90
	for f in frames:
		var _t := clock.advance(1.0 / 60.0)
		var sec := float(f) / 60.0
		var stalled := period > 0.0 and fmod(sec, period) >= period - stall
		if stalled:
			continue
		var before := int(server_at)
		server_at += pace * float(rate) / 60.0
		if int(server_at) == before:
			continue
		clock.sync_from_server(int(server_at), 20.0)
		clock.note_input_lead(clock.tick, clock.tick - int(server_at))
		if f > frames / 3:
			lead_max = maxi(lead_max, clock.tick - int(server_at))
		lead_end = clock.tick - int(server_at)
	var d := clock.describe()
	print("%-32s pace=%.3f lead_max=%d lead_end=%d snaps=%s" % [label, clock.server_pace(), lead_max, lead_end, str(d.get("snaps"))])
