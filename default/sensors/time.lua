-- time: system time, time zone and its offset, current and available clock sources
-- Source: the C library clock (os.time, os.date), /sys/devices/system/clocksource/clocksource*/

-- Settings
local clocksource_dir = lunasense.setting("clocksource_dir", "/sys/devices/system/clocksource")

local now = os.time()
lunasense.add{ id = "time_now", name = "System time", value = os.date("!%Y-%m-%dT%H:%M:%S+00:00", now), class = "timestamp" }
-- "+0200" -> 7200 s
local sign, hours, minutes = os.date("%z", now):match("^([+-])(%d%d)(%d%d)$")
if sign then
	local offset = (tonumber(hours) * 3600 + tonumber(minutes) * 60) * (sign == "-" and -1 or 1)
	lunasense.add{ id = "time_zone", name = "Time zone", value = os.date("%Z", now) }
	lunasense.add{ id = "time_zone_offset", name = "Time zone offset", value = offset, unit = "s" }
end

for _, entry in ipairs(lunasense.list(clocksource_dir)) do
	local number = entry:match("^clocksource(%d+)$")
	if number then
		local dir = clocksource_dir .. "/" .. entry
		local label = "Clock source " .. number .. " "
		lunasense.add{ id = lunasense.id("time", entry, "current"), name = label .. "current", value = lunasense.read(dir .. "/current_clocksource") }
		-- "tsc hpet acpi_pm" -> "tsc, hpet, acpi_pm"
		local available = lunasense.read(dir .. "/available_clocksource")
		if available then
			available = available:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", ", ")
		end
		lunasense.add{ id = lunasense.id("time", entry, "available"), name = label .. "available", value = available }
	end
end
