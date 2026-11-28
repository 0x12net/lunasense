-- Finds the first hwmon device exposed by a known CPU temperature driver.
local drivers = { coretemp = true, k10temp = true, zenpower = true, cpu_thermal = true }

local function read(path)
	local file = io.open(path, "r")
	if not file then return nil end
	local content = file:read("l")
	file:close()
	return content
end

local temp
for i = 0, 31 do
	local base = "/sys/class/hwmon/hwmon" .. i
	if drivers[read(base .. "/name") or ""] then
		temp = tonumber(read(base .. "/temp1_input"))
		if temp then break end
	end
end
assert(temp, "no CPU temperature sensor found")

sensor.value = string.format("%.1f", temp / 1000)
sensor.name = "CPU Temperature"
sensor.id = "cpu_temp"
sensor.unit = "°C"
sensor.class = "temperature"
