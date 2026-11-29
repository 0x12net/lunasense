-- loadavg: load averages over 1, 5 and 15 minutes
-- Source: /proc/loadavg
-- Settings
local loadavg_path = lunasense.setting("loadavg_path", "/proc/loadavg")

local content = lunasense.read(loadavg_path)
if content then
	local load1, load5, load15 = content:match("^(%S+)%s+(%S+)%s+(%S+)")
	load1, load5, load15 = tonumber(load1), tonumber(load5), tonumber(load15)
	if not load15 then
		error("unexpected format of " .. loadavg_path .. ": " .. content)
	end
	lunasense.add{ id = "loadavg_load1", name = "Load 1m", value = load1 }
	lunasense.add{ id = "loadavg_load5", name = "Load 5m", value = load5 }
	lunasense.add{ id = "loadavg_load15", name = "Load 15m", value = load15 }
end
