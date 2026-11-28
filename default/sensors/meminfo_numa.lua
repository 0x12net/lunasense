-- meminfo_numa: memory statistics per NUMA node in bytes, and NUMA allocation rates
-- Source: /sys/devices/system/node/node*/meminfo and numastat
-- Settings
local node_dir = "/sys/devices/system/node"

for _, name in ipairs(lunasense.list(node_dir)) do
	local node = name:match("^node(%d+)$")
	if node then
		local dir = node_dir .. "/" .. name
		-- "Node 0 MemTotal:       22534620 kB"
		for line in lunasense.lines(dir .. "/meminfo") do
			local key, value, unit = line:match("^Node%s+%d+%s+([^:]+):%s+(%d+)%s*(%S*)$")
			if not key then
				error("unexpected line in " .. dir .. "/meminfo: " .. line)
			end
			value = tonumber(value)
			local size = unit == "kB"
			if size then
				value = value * 1024
			end
			lunasense.add{
				id = lunasense.id("meminfo_numa", "node" .. node, (key:gsub("%((.-)%)", "_%1"))),
				name = "Memory node " .. node .. " " .. key,
				value = value,
				unit = size and "B" or nil,
				class = size and "data_size" or nil,
			}
		end
		-- Counters of pages allocated: "numa_hit 46296742"
		for line in lunasense.lines(dir .. "/numastat") do
			local key, value = line:match("^(%S+)%s+(%d+)$")
			if not key then
				error("unexpected line in " .. dir .. "/numastat: " .. line)
			end
			local id = lunasense.id("meminfo_numa", "node" .. node, key)
			lunasense.add{
				id = id,
				name = "Memory node " .. node .. " " .. key:gsub("_", " "),
				value = lunasense.round(lunasense.rate(id, tonumber(value)), 1),
				unit = "/s",
			}
		end
	end
end
