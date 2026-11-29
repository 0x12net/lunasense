-- arp: number of ARP (IPv4 neighbour) entries per network device
-- Source: /proc/net/arp
-- Settings
local arp_path = lunasense.setting("arp_path", "/proc/net/arp")
-- Devices to ignore (exact names); node_exporter has no device filter by default.
local device_exclude = lunasense.setting("device_exclude", {})

local excluded = {}
for _, name in ipairs(device_exclude) do
	excluded[name] = true
end

local counts = {}
local devices = {}
local header = true
for line in lunasense.lines(arp_path) do
	if header then
		if not line:find("^IP address") then
			error("unexpected header in " .. arp_path .. ": " .. line)
		end
		header = false
	elseif line:find("%S") then
		-- IP address, HW type, Flags, HW address, Mask, Device
		local device = line:match("^%S+%s+%S+%s+%S+%s+%S+%s+%S+%s+(%S+)%s*$")
		if not device then
			error("unexpected line in " .. arp_path .. ": " .. line)
		end
		if not excluded[device] then
			if not counts[device] then
				counts[device] = 0
				devices[#devices + 1] = device
			end
			counts[device] = counts[device] + 1
		end
	end
end

table.sort(devices)
for _, device in ipairs(devices) do
	lunasense.add({
		id = lunasense.id("arp", device, "entries"),
		name = "ARP " .. device .. " entries",
		value = counts[device],
	})
end
