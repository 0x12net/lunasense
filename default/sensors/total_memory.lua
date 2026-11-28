local function meminfo()
	local values = {}
	for line in io.lines("/proc/meminfo") do
		local key, value = string.match(line, "^(%w+):%s+(%d+)")
		if key then values[key] = tonumber(value) end
	end
	return values
end

local mem = meminfo()
sensor.value = string.format("%.1f", mem.MemTotal / 1000000)
sensor.name = "Total memory"
sensor.id = "total_mem"
sensor.unit = "GB"
sensor.class = "None"
