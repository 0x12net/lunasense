-- netclass: operational state, carrier, link speed and MTU of each network interface
-- Source: /sys/class/net/<interface>/{operstate,carrier,speed,mtu}
-- Settings
local net_dir = lunasense.setting("net_dir", "/sys/class/net")
-- Lua patterns of interfaces to ignore. node_exporter ignores none by default ("^$"); the container
-- interfaces (Docker, Calico, Cilium/LXC) are excluded here so that container hosts stay well below 1000 values.
local device_exclude = lunasense.setting("device_exclude", { "^veth", "^cali", "^lxc" })

local function excluded(name)
	for _, pattern in ipairs(device_exclude) do
		if name:find(pattern) then
			return true
		end
	end
	return false
end

for _, device in ipairs(lunasense.list(net_dir)) do
	local dir = net_dir .. "/" .. device
	-- bonding_masters and other plain files have no operstate
	local operstate = lunasense.read(dir .. "/operstate")
	if operstate and not excluded(device) then
		lunasense.add({
			id = lunasense.id("netclass", device, "operstate"),
			name = "Network " .. device .. " state",
			value = operstate,
		})
		-- carrier and speed cannot be read while the interface is down
		local carrier = lunasense.number(dir .. "/carrier")
		if carrier then
			lunasense.add({
				id = lunasense.id("netclass", device, "carrier"),
				name = "Network " .. device .. " carrier",
				value = carrier == 1,
			})
		end
		local speed = lunasense.number(dir .. "/speed")
		if speed and speed >= 0 then
			lunasense.add({
				id = lunasense.id("netclass", device, "speed"),
				name = "Network " .. device .. " speed",
				value = speed,
				unit = "Mbit/s",
				class = "data_rate",
			})
		end
		lunasense.add({
			id = lunasense.id("netclass", device, "mtu"),
			name = "Network " .. device .. " MTU",
			value = lunasense.number(dir .. "/mtu"),
			-- The size of a packet, not an amount of data: stays in bytes.
			unit = "B",
		})
	end
end
