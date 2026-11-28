local function meminfo()
	local values = {}
	for line in io.lines("/proc/meminfo") do
		local key, value = string.match(line, "^(%w+):%s+(%d+)")
		if key then values[key] = tonumber(value) end
	end
	return values
end

local mem = meminfo()
sensor.value = string.format("%.1f", 100 - 100 * mem.MemAvailable / mem.MemTotal)
sensor.name = "Memory usage"
sensor.id = "mem_usage"
sensor.unit = "%"
sensor.class = "None"
