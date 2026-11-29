-- timex: kernel clock discipline: synchronization, frequency adjustment and offset
-- Source: `timedatectl show`, `timedatectl show-timesync --all` (systemd-timesyncd), `chronyc tracking` (chrony)

-- Settings
local timedatectl = lunasense.setting("timedatectl", "timedatectl")
local chronyc = lunasense.setting("chronyc", "chronyc")

-- node_exporter reads these values with the adjtimex(2) syscall, impossible from Lua: the tools
-- give a part of them (no maximum and estimated errors, status bits, TAI offset, PPS values).
-- Each missing tool or stopped daemon means fewer values, not an error.

-- Whether the kernel clock is synchronized (adjtimex does not return TIME_ERROR), whatever the daemon.
local show = lunasense.run(timedatectl .. " show") or ""
local synchronized = show:match("NTPSynchronized=(%a+)")
if synchronized then
	lunasense.add{ id = "timex_sync_status", name = "Clock synchronized", value = synchronized == "yes" }
end

local frequency, offset
-- chrony: "Frequency : 12.345 ppm slow" (the clock would run slow without the correction,
-- the adjustment is +12.345 ppm), "System time : 0.000012 seconds fast of NTP time".
local tracking = lunasense.run(chronyc .. " tracking")
if tracking then
	local value, direction = tracking:match("\nFrequency%s*:%s*([%d.]+) ppm (%a+)")
	if value then
		frequency = tonumber(value) * (direction == "fast" and -1 or 1)
	end
	value, direction = tracking:match("\nSystem time%s*:%s*([%d.]+) seconds (%a+)")
	if value then
		-- Correction still to apply: positive when the clock is behind NTP time.
		offset = tonumber(value) * (direction == "fast" and -1 or 1)
	end
end
-- systemd-timesyncd: Frequency=525767 is the adjtimex frequency, in 2^-16 ppm.
if not frequency then
	local timesync = lunasense.run(timedatectl .. " show-timesync --all") or ""
	local raw = tonumber(timesync:match("\nFrequency=(%-?%d+)") or timesync:match("^Frequency=(%-?%d+)") or "")
	frequency = raw and raw / 65536
end

if frequency then
	lunasense.add{ id = "timex_frequency_adjustment", name = "Clock frequency adjustment", value = lunasense.round(frequency, 3), unit = "ppm" }
end
if offset then
	lunasense.add{ id = "timex_offset", name = "Clock offset", value = offset, unit = "s", class = "duration" }
end
