-- udp_queues: memory allocated in the kernel for UDP datagrams in the send and receive queues, IPv4 and IPv6
-- Source: /proc/net/udp, /proc/net/udp6
-- Settings
-- Network sizes in MB, not in GB (the size_unit setting overrides it)
lunasense.size_unit = "MB"
local udp_paths = lunasense.setting("udp_paths", { v4 = "/proc/net/udp", v6 = "/proc/net/udp6" })

for _, ip in ipairs({ "v4", "v6" }) do
	local path = udp_paths[ip]
	local file = io.open(path, "r")
	if file then
		local tx, rx = 0, 0
		local header = true
		for line in file:lines() do
			if header then
				header = false
			else
				-- sl local_address rem_address st tx_queue:rx_queue ...
				local t, r = line:match("^%s*%d+:%s+%S+%s+%S+%s+%x+%s+(%x+):(%x+)")
				if not t then
					error("unexpected line in " .. path .. ": " .. line)
				end
				tx = tx + tonumber(t, 16)
				rx = rx + tonumber(r, 16)
			end
		end
		file:close()
		local label = ip == "v4" and "UDP" or "UDP6"
		lunasense.add({
			id = lunasense.id("udp_queues", ip, "tx"),
			name = label .. " send queue",
			value = tx,
			unit = "B",
			class = "data_size",
		})
		lunasense.add({
			id = lunasense.id("udp_queues", ip, "rx"),
			name = label .. " receive queue",
			value = rx,
			unit = "B",
			class = "data_size",
		})
	end
end
