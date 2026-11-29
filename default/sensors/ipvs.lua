-- ipvs: IPVS (Linux virtual server) connection, packet and byte rates, services, backends and their connections
-- Source: /proc/net/ip_vs_stats, /proc/net/ip_vs
-- Settings
local stats_path = lunasense.setting("stats_path", "/proc/net/ip_vs_stats")
local services_path = lunasense.setting("services_path", "/proc/net/ip_vs")

local file = io.open(stats_path, "r")
if not file then
	-- IPVS module not loaded
	return
end
file:read("l")
file:read("l")
-- Third line: totals in hexadecimal: connections, incoming packets, outgoing packets, incoming bytes, outgoing bytes
local line = file:read("l") or ""
file:close()
local totals = {}
for word in line:gmatch("%S+") do
	totals[#totals + 1] = tonumber(word, 16)
end
if #totals ~= 5 then
	error("unexpected line in " .. stats_path .. ": " .. line)
end

local counters = {
	{ "connections", "IPVS connections", "/s" },
	{ "incoming_packets", "IPVS incoming packets", "/s" },
	{ "outgoing_packets", "IPVS outgoing packets", "/s" },
	{ "incoming_bytes", "IPVS incoming", "B/s", "data_rate" },
	{ "outgoing_bytes", "IPVS outgoing", "B/s", "data_rate" },
}
for index, counter in ipairs(counters) do
	lunasense.add({
		id = lunasense.id("ipvs", counter[1]),
		name = counter[2],
		value = lunasense.round(lunasense.rate(counter[1], totals[index]), 2),
		unit = counter[3],
		class = counter[4],
	})
end

-- Backends: summed over all services (one value per backend could be thousands with kube-proxy)
-- "TCP  C0A80016:0CEA wlc" starts a service, "  -> C0A85216:0CEA Tunnel 100 248 2" is a backend
local services, backends, weighted, active, inactive = 0, 0, 0, 0, 0
local found = false
for entry in lunasense.lines(services_path) do
	found = true
	if entry:find("^%u+%s") and not entry:find("^IP Virtual") and not entry:find("^Prot ") then
		services = services + 1
	elseif entry:find("^%s+%->") and not entry:find("RemoteAddress") then
		local weight, act, inact = entry:match("^%s+%->%s+%S+%s+%S+%s+(%d+)%s+(%d+)%s+(%d+)")
		if not weight then
			error("unexpected line in " .. services_path .. ": " .. entry)
		end
		backends = backends + 1
		if tonumber(weight) > 0 then
			weighted = weighted + 1
		end
		active = active + tonumber(act)
		inactive = inactive + tonumber(inact)
	end
end
if found then
	lunasense.add({ id = "ipvs_services", name = "IPVS services", value = services })
	lunasense.add({ id = "ipvs_backends", name = "IPVS backends", value = backends })
	lunasense.add({ id = "ipvs_backends_weighted", name = "IPVS backends with weight", value = weighted })
	lunasense.add({ id = "ipvs_backend_connections_active", name = "IPVS active connections", value = active })
	lunasense.add({ id = "ipvs_backend_connections_inactive", name = "IPVS inactive connections", value = inactive })
end
