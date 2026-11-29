-- bonding: number of slaves and of active (MII up) slaves per bonding interface
-- Source: /sys/class/net/bonding_masters, /sys/class/net/<bond>/bonding/slaves, .../lower_<slave>/bonding_slave/mii_status
-- Settings
local net_dir = lunasense.setting("net_dir", "/sys/class/net")

local masters = lunasense.read(net_dir .. "/bonding_masters")
if masters then
	for master in masters:gmatch("%S+") do
		local slaves = lunasense.read(net_dir .. "/" .. master .. "/bonding/slaves")
		if slaves then
			local total, active = 0, 0
			for slave in slaves:gmatch("%S+") do
				local base = net_dir .. "/" .. master
				-- Older kernels use the slave_ prefix
				local state = lunasense.read(base .. "/lower_" .. slave .. "/bonding_slave/mii_status")
					or lunasense.read(base .. "/slave_" .. slave .. "/bonding_slave/mii_status")
				total = total + 1
				if state and state:match("^%s*(%S*)") == "up" then
					active = active + 1
				end
			end
			lunasense.add({
				id = lunasense.id("bonding", master, "slaves"),
				name = "Bond " .. master .. " slaves",
				value = total,
			})
			lunasense.add({
				id = lunasense.id("bonding", master, "active"),
				name = "Bond " .. master .. " active slaves",
				value = active,
			})
		end
	end
end
