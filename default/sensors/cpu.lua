-- cpu: CPU time per mode in %, total and per core usage, from the kernel counters
-- Source: /proc/stat
-- Settings
local stat_path = lunasense.setting("stat_path", "/proc/stat")
-- Per core usage only up to this many cores (one value per core)
local max_cores = lunasense.setting("max_cores", 256)

-- Columns of a "cpu" line of /proc/stat, in USER_HZ ticks.
-- guest and guest_nice are already counted in user and nice.
local modes = { "user", "nice", "system", "idle", "iowait", "irq", "softirq", "steal", "guest", "guest_nice" }

-- Sum of the times counted once (everything but guest and guest_nice).
local function total_of(times)
	local total = 0
	for index = 1, 8 do
		total = total + (times[index] or 0)
	end
	return total
end

local cores = 0
local per_core = {}
for line in lunasense.lines(stat_path) do
	local cpu, rest = line:match("^cpu(%d*)%s+(.*)$")
	if cpu then
		local times = {}
		for number in rest:gmatch("%d+") do
			times[#times + 1] = tonumber(number)
		end
		if #times < 4 then
			error("unexpected line in " .. stat_path .. ": " .. line)
		end
		local total = total_of(times)
		local busy = total - times[4] - (times[5] or 0)
		if cpu == "" then
			for index, mode in ipairs(modes) do
				if times[index] then
					lunasense.add{
						id = lunasense.id("cpu", mode),
						name = "CPU " .. mode:gsub("_", " "),
						value = lunasense.round(lunasense.ratio(mode, times[index], total), 1),
						unit = "%",
					}
				end
			end
			lunasense.add{
				id = "cpu_usage",
				name = "CPU usage",
				value = lunasense.round(lunasense.ratio("usage", busy, total), 1),
				unit = "%",
			}
		else
			cores = cores + 1
			per_core[#per_core + 1] = {
				id = lunasense.id("cpu", "core" .. cpu, "usage"),
				name = "CPU core " .. cpu .. " usage",
				value = lunasense.round(lunasense.ratio("core" .. cpu, busy, total), 1),
				unit = "%",
			}
		end
	end
end

-- Published after counting the cores, to stay well below 1000 values on very large machines
if cores <= max_cores then
	for _, entry in ipairs(per_core) do
		lunasense.add(entry)
	end
end

if cores > 0 then
	lunasense.add{ id = "cpu_cores", name = "CPU cores", value = cores }
end
