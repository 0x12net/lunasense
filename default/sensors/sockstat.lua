-- sockstat: sockets in use per protocol (IPv4 and IPv6), orphaned and TIME_WAIT TCP sockets, socket memory
-- Source: /proc/net/sockstat, /proc/net/sockstat6, getconf PAGESIZE (once)
-- Settings
-- Network sizes in MB, not in GB (the size_unit setting overrides it)
lunasense.size_unit = "MB"
local sockstat_paths = lunasense.setting("sockstat_paths", { "/proc/net/sockstat", "/proc/net/sockstat6" })

-- "mem" is in pages: the page size is asked once and kept in a global
if sockstat_page_size == nil then
	sockstat_page_size = tonumber(lunasense.run("getconf PAGESIZE") or "") or 4096
end

local fields = {
	inuse = "in use",
	orphan = "orphaned",
	tw = "time wait",
	alloc = "allocated",
}

for _, path in ipairs(sockstat_paths) do
	for line in lunasense.lines(path) do
		local protocol, rest = line:match("^(%w+):(.*)$")
		if not protocol then
			error("unexpected line in " .. path .. ": " .. line)
		end
		if protocol == "sockets" then
			local used = rest:match("used%s+(%d+)")
			lunasense.add({ id = "sockstat_sockets_used", name = "Sockets used", value = tonumber(used) })
		else
			for key, value in rest:gmatch("(%a+)%s+(%d+)") do
				value = tonumber(value)
				local id = lunasense.id("sockstat", protocol, key)
				if fields[key] then
					lunasense.add({ id = id, name = "Sockets " .. protocol .. " " .. fields[key], value = value })
				elseif key == "mem" then
					lunasense.add({
						id = id,
						name = "Sockets " .. protocol .. " memory",
						value = value * sockstat_page_size,
						unit = "B",
						class = "data_size",
					})
				elseif key == "memory" then
					-- FRAG memory, already in bytes
					lunasense.add({
						id = id,
						name = "Sockets " .. protocol .. " memory",
						value = value,
						unit = "B",
						class = "data_size",
					})
				end
			end
		end
	end
end
