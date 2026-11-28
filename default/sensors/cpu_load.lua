-- Load since the previous run: /proc/stat counters are cumulative since boot.
-- Globals survive between runs, the sensor table does not.
local file = assert(io.open("/proc/stat", "r"))
local line = file:read("l") --first line, aggregated "cpu" counters
file:close()

local total = 0
local idle = 0
local index = 0
for value in string.gmatch(line, "%d+") do
	index = index + 1
	-- guest and guest_nice (9, 10) are already included in user and nice
	if index <= 8 then
		total = total + tonumber(value)
	end
	-- idle (4) and iowait (5)
	if index == 4 or index == 5 then
		idle = idle + tonumber(value)
	end
end

local delta_total = total - (cpu_load_prev_total or 0)
local delta_idle = idle - (cpu_load_prev_idle or 0)
cpu_load_prev_total = total
cpu_load_prev_idle = idle

local load = 0
if delta_total > 0 then
	load = 100 * (delta_total - delta_idle) / delta_total
end

sensor.value = string.format("%.1f", load)
sensor.name = "CPU Load"
sensor.id = "cpu_load"
sensor.unit = "%"
sensor.class = "None"
