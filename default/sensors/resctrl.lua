-- resctrl: memory bandwidth and last level cache occupancy per L3 domain (Intel RDT, AMD QoS)
-- Source: /sys/fs/resctrl/mon_data/mon_L3_*/{mbm_total_bytes,mbm_local_bytes,llc_occupancy}

-- Settings
local resctrl_dir = lunasense.setting("resctrl_dir", "/sys/fs/resctrl")

-- Only the root group, like node_exporter. The filesystem must be mounted (by root):
-- mount -t resctrl resctrl /sys/fs/resctrl
-- The files read "Unavailable" while the counters are not ready: no value then.
local data_dir = resctrl_dir .. "/mon_data"
for _, entry in ipairs(lunasense.list(data_dir)) do
	local domain = entry:match("^mon_L3_(%d+)$")
	if domain then
		local dir = data_dir .. "/" .. entry
		local label = "L3 domain " .. tonumber(domain) .. " "
		local key = "domain" .. tonumber(domain)
		local function bandwidth(file, field, name)
			local bytes = lunasense.number(dir .. "/" .. file)
			if bytes then
				lunasense.add{
					id = lunasense.id("resctrl", key, field),
					name = label .. name,
					value = lunasense.round(lunasense.rate(key .. file, bytes)),
					unit = "B/s",
					class = "data_rate",
				}
			end
		end
		-- total includes the memory of the remote sockets, local only the memory of this domain
		bandwidth("mbm_total_bytes", "memory_bandwidth", "memory bandwidth")
		bandwidth("mbm_local_bytes", "local_memory_bandwidth", "local memory bandwidth")
		local occupancy = lunasense.number(dir .. "/llc_occupancy")
		if occupancy then
			lunasense.add{
				id = lunasense.id("resctrl", key, "llc_occupancy"),
				name = label .. "LLC occupancy",
				value = occupancy,
				unit = "B",
				class = "data_size",
			}
		end
	end
end
