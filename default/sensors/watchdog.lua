-- watchdog: state, timeouts and time left of the hardware and software watchdogs
-- Source: /sys/class/watchdog/watchdog*/{identity,state,timeout,pretimeout,timeleft,bootstatus,nowayout}

-- Settings
local watchdog_dir = lunasense.setting("watchdog_dir", "/sys/class/watchdog")

for _, watchdog in ipairs(lunasense.list(watchdog_dir)) do
	if watchdog:match("^watchdog%d+$") then
		local dir = watchdog_dir .. "/" .. watchdog
		local label = "Watchdog " .. watchdog:sub(9) .. " "
		local function add(field, name, value, unit, class)
			if value ~= nil then
				lunasense.add{ id = lunasense.id("watchdog", watchdog, field), name = label .. name, value = value, unit = unit, class = class }
			end
		end
		add("identity", "identity", lunasense.read(dir .. "/identity"))
		-- "active" or "inactive" (opened by a daemon or not)
		add("state", "state", lunasense.read(dir .. "/state"))
		add("timeout", "timeout", lunasense.number(dir .. "/timeout"), "s", "duration")
		add("pretimeout", "pretimeout", lunasense.number(dir .. "/pretimeout"), "s", "duration")
		-- Only some drivers can tell the time left.
		add("timeleft", "time left", lunasense.number(dir .. "/timeleft"), "s", "duration")
		-- Bit field of the cause of the last reboot (WDIOF_*), 0 when not caused by the watchdog.
		add("bootstatus", "boot status", lunasense.number(dir .. "/bootstatus"))
		local nowayout = lunasense.number(dir .. "/nowayout")
		add("nowayout", "nowayout", nowayout and nowayout ~= 0)
	end
end
