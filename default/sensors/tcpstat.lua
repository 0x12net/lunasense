-- tcpstat: number of TCP connections per state (IPv4 and IPv6) and bytes waiting in their queues
-- Source: /proc/net/tcp, /proc/net/tcp6
-- Settings
-- Network sizes in MB, not in GB (the size_unit setting overrides it)
lunasense.size_unit = "MB"
local tcp_paths = lunasense.setting("tcp_paths", { "/proc/net/tcp", "/proc/net/tcp6" })

-- Kernel state numbers (include/net/tcp_states.h)
local states = {
	{ 0x01, "established", "established" },
	{ 0x02, "syn_sent", "SYN sent" },
	{ 0x03, "syn_recv", "SYN received" },
	{ 0x04, "fin_wait1", "FIN wait 1" },
	{ 0x05, "fin_wait2", "FIN wait 2" },
	{ 0x06, "time_wait", "time wait" },
	{ 0x07, "close", "close" },
	{ 0x08, "close_wait", "close wait" },
	{ 0x09, "last_ack", "last ACK" },
	{ 0x0A, "listen", "listen" },
	{ 0x0B, "closing", "closing" },
}

local counts = {}
local tx_queued, rx_queued = 0, 0
local found = false
for _, path in ipairs(tcp_paths) do
	local file = io.open(path, "r")
	if file then
		found = true
		-- Header line
		file:read("l")
		-- One match per line, on the state and the queues only: cheap with many connections
		for line in file:lines() do
			local state, tx, rx = line:match("^%s*%d+:%s+%S+%s+%S+%s+(%x+)%s+(%x+):(%x+)")
			if not state then
				file:close()
				error("unexpected line in " .. path .. ": " .. line)
			end
			counts[state] = (counts[state] or 0) + 1
			-- For LISTEN sockets the queues are connection backlogs, not bytes
			if tonumber(state, 16) ~= 0x0A then
				tx_queued = tx_queued + tonumber(tx, 16)
				rx_queued = rx_queued + tonumber(rx, 16)
			end
		end
		file:close()
	end
end

if found then
	-- The counts are keyed by the hexadecimal text: normalize
	local by_number = {}
	for text, count in pairs(counts) do
		local number = tonumber(text, 16)
		by_number[number] = (by_number[number] or 0) + count
	end
	for _, state in ipairs(states) do
		lunasense.add({
			id = lunasense.id("tcpstat", state[2]),
			name = "TCP connections " .. state[3],
			value = by_number[state[1]] or 0,
		})
	end
	lunasense.add({
		id = "tcpstat_tx_queued_bytes",
		name = "TCP send queues",
		value = tx_queued,
		unit = "B",
		class = "data_size",
	})
	lunasense.add({
		id = "tcpstat_rx_queued_bytes",
		name = "TCP receive queues",
		value = rx_queued,
		unit = "B",
		class = "data_size",
	})
end
