-- ethtool: error, drop and miss counters per second of the network interface drivers (ethtool -S)
-- Source: /sys/class/net/<interface>/device, ethtool -S <interface>
-- Settings
local net_dir = lunasense.setting("net_dir", "/sys/class/net")
-- Command printing the driver statistics, %s is the interface
local ethtool_command = lunasense.setting("ethtool_command", "ethtool -S %s")
-- Interfaces to ignore (Lua patterns). node_exporter has no device filter by default; container veth
-- interfaces are excluded here.
local device_exclude = lunasense.setting("device_exclude", { "^veth" })
-- node_exporter includes every statistic (".*"), hundreds on some drivers: keep the statistics whose
-- name contains one of these Lua patterns (traffic itself is in netdev)...
local stat_include = lunasense.setting("stat_include", { "err", "drop", "discard", "miss", "timeout", "collision", "crc", "abort", "underrun", "overrun" })
-- ...and none of these (per queue or per CPU statistics, e.g. "tx_queue_0_drops", "rx3_dropped")
local stat_exclude = lunasense.setting("stat_exclude", { "%d" })
-- At most this many statistics per interface
local max_stats = lunasense.setting("max_stats", 40)
-- At most this many values for the whole script (many VFs or representors on a host)
local max_values = lunasense.setting("max_values", 400)

local function matches(name, patterns)
	for _, pattern in ipairs(patterns) do
		if name:find(pattern) then
			return true
		end
	end
	return false
end

for _, device in ipairs(lunasense.list(net_dir)) do
	-- Only interfaces backed by a device (virtual interfaces have no driver statistics),
	-- names made of safe characters for the shell
	if
		device:find("^[%w_.:-]+$")
		and #lunasense.list(net_dir .. "/" .. device .. "/device") > 0
		and not matches(device, device_exclude)
	then
		local output = lunasense.run(string.format(ethtool_command, device))
		if output == nil then
			-- ethtool missing, or no statistics for this driver
			goto next_device
		end
		local count = 0
		local seen = {}
		for line in output:gmatch("[^\n]+") do
			-- "     rx_missed: 401"; names may contain spaces and dots ("port.rx_dropped")
			local stat, value = line:match("^%s+(.-):%s+(%d+)%s*$")
			if stat then
				local key = stat:lower():gsub("[^%w]+", "_")
				if
					not seen[key]
					and count < max_stats
					and #sensor.values < max_values
					and matches(key, stat_include)
					and not matches(key, stat_exclude)
				then
					seen[key] = true
					count = count + 1
					local id = lunasense.id("ethtool", device, key)
					lunasense.add({
						id = id,
						name = "Ethtool " .. device .. " " .. stat,
						value = lunasense.round(lunasense.rate(id, tonumber(value)), 2),
						unit = "/s",
					})
				end
			end
		end
	end
	::next_device::
end
