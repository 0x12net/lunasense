-- /sys/devices/system/cpu/online contains ranges like "0-3,6,8-11"
local file = assert(io.open("/sys/devices/system/cpu/online", "r"))
local online = file:read("l")
file:close()

local cores = 0
for range in string.gmatch(online, "[^,]+") do
	local first, last = string.match(range, "^(%d+)-(%d+)$")
	if first then
		cores = cores + tonumber(last) - tonumber(first) + 1
	else
		cores = cores + 1
	end
end

sensor.value = string.format("%d", cores)
sensor.name = "Cpu cores"
sensor.id = "cpu_cores"
sensor.class = "None"
