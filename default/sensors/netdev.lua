-- netdev: bytes, packets, errors and drops per second, and total bytes, received and transmitted by each network interface
-- Source: /proc/net/dev
-- Settings
-- Network sizes in MB, not in GB (the size_unit setting overrides it)
lunasense.size_unit = "MB"
local netdev_path = lunasense.setting("netdev_path", "/proc/net/dev")
-- Lua patterns of interfaces to ignore. node_exporter has no such default: container interfaces
-- (Docker veth, Calico cali, LXC/Cilium lxc) would give 10 values each on container hosts.
local device_exclude = lunasense.setting("device_exclude", { "^veth", "^cali", "^lxc" })
-- Lua patterns of interfaces to keep (all when empty); device_exclude still applies.
local device_include = lunasense.setting("device_include", {})

local function matches(name, patterns)
	for _, pattern in ipairs(patterns) do
		if name:find(pattern) then
			return true
		end
	end
	return false
end

-- Columns of /proc/net/dev after the interface name
local fields = {
	{ 1, "rx_bytes", "received", "B/s", "data_rate" },
	{ 2, "rx_packets", "received packets", "/s" },
	{ 3, "rx_errors", "receive errors", "/s" },
	{ 4, "rx_drops", "receive drops", "/s" },
	{ 9, "tx_bytes", "transmitted", "B/s", "data_rate" },
	{ 10, "tx_packets", "transmitted packets", "/s" },
	{ 11, "tx_errors", "transmit errors", "/s" },
	{ 12, "tx_drops", "transmit drops", "/s" },
}

local line_number = 0
for line in lunasense.lines(netdev_path) do
	line_number = line_number + 1
	-- Two header lines
	if line_number > 2 then
		local device, rest = line:match("^%s*([^%s:]+):(.*)$")
		if not device then
			error("unexpected line in " .. netdev_path .. ": " .. line)
		end
		if
			not matches(device, device_exclude)
			and (#device_include == 0 or matches(device, device_include))
		then
			local values = {}
			for word in rest:gmatch("%S+") do
				values[#values + 1] = tonumber(word)
			end
			if #values < 16 then
				error("unexpected line in " .. netdev_path .. ": " .. line)
			end
			for _, field in ipairs(fields) do
				local id = lunasense.id("netdev", device, field[2])
				lunasense.add({
					id = id,
					name = "Network " .. device .. " " .. field[3],
					value = lunasense.round(lunasense.rate(id, values[field[1]]), 2),
					unit = field[4],
					class = field[5],
				})
			end
			-- Bytes since the boot: Home Assistant makes daily or monthly totals of
			-- them (the traffic is often billed), exact even when runs are missed.
			for _, total in ipairs({ { 1, "rx_total", "received total" }, { 9, "tx_total", "transmitted total" } }) do
				lunasense.add({
					id = lunasense.id("netdev", device, total[2]),
					name = "Network " .. device .. " " .. total[3],
					value = values[total[1]],
					unit = "B",
					class = "data_size",
					state_class = "total_increasing",
				})
			end
		end
	end
end
