-- meminfo: every field of the kernel memory statistics in bytes, and the memory used in %
-- Source: /proc/meminfo
-- Settings
local meminfo_path = lunasense.setting("meminfo_path", "/proc/meminfo")

local fields = {}
for line in lunasense.lines(meminfo_path) do
	local key, value, unit = line:match("^([^:]+):%s+(%d+)%s*(%S*)$")
	if not key then
		error("unexpected line in " .. meminfo_path .. ": " .. line)
	end
	value = tonumber(value)
	if unit == "kB" then
		value = value * 1024
	end
	fields[key] = value
	-- HugePages_Total and the like are counts, the others sizes
	local size = unit == "kB"
	lunasense.add{
		id = lunasense.id("meminfo", (key:gsub("%((.-)%)", "_%1"))),
		name = "Memory " .. key,
		value = value,
		unit = size and "B" or nil,
		class = size and "data_size" or nil,
	}
end

if fields.MemTotal and fields.MemAvailable and fields.MemTotal > 0 then
	lunasense.add{
		id = "meminfo_used",
		name = "Memory used",
		value = lunasense.round(100 * (1 - fields.MemAvailable / fields.MemTotal), 1),
		unit = "%",
	}
end
