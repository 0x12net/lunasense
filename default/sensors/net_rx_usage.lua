-- Bytes received by the interface of the default route.
local iface
for line in io.lines("/proc/net/route") do
	local name, destination = string.match(line, "^(%S+)%s+(%x+)")
	if destination == "00000000" then
		iface = name
		break
	end
end
assert(iface, "no default route")

local file = assert(io.open("/sys/class/net/" .. iface .. "/statistics/rx_bytes", "r"))
local bytes = tonumber(file:read("l"))
file:close()

sensor.value = string.format("%.3f", bytes / 1073741824)
sensor.name = "Network RX usage"
sensor.id = "net_rx_usage"
sensor.unit = "GiB"
sensor.class = "None"
