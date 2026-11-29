-- meminfo_numa: memory statistics per NUMA node in bytes, and NUMA allocation rates
-- Source: /sys/devices/system/node/node*/meminfo and numastat
-- Settings
local node_dir = lunasense.setting("node_dir", "/sys/devices/system/node")
-- Published fields (node_exporter publishes all of them, about 45 per node)
local meminfo_fields = lunasense.setting("meminfo_fields", {
	MemTotal = true,
	MemFree = true,
	MemUsed = true,
	FilePages = true,
	AnonPages = true,
	Slab = true,
	HugePages_Total = true,
	HugePages_Free = true,
	HugePages_Surp = true,
})
local numastat_fields = lunasense.setting("numastat_fields", { numa_hit = true, numa_miss = true, other_node = true })
-- A single node repeats the values of meminfo: nothing is published then.
local skip_single_node = lunasense.setting("skip_single_node", true)

local nodes = {}
for _, name in ipairs(lunasense.list(node_dir)) do
	if name:match("^node%d+$") then
		nodes[#nodes + 1] = name
	end
end
if skip_single_node and #nodes < 2 then
	return
end

for _, name in ipairs(nodes) do
	local node = name:match("^node(%d+)$")
	local dir = node_dir .. "/" .. name
	-- "Node 0 MemTotal:       22534620 kB"
	for line in lunasense.lines(dir .. "/meminfo") do
		local key, value, unit = line:match("^Node%s+%d+%s+([^:]+):%s+(%d+)%s*(%S*)$")
		if not key then
			error("unexpected line in " .. dir .. "/meminfo: " .. line)
		end
		if meminfo_fields[key] then
			local size = unit == "kB"
			lunasense.add{
				id = lunasense.id("meminfo_numa", "node" .. node, key),
				name = "Memory node " .. node .. " " .. key,
				value = tonumber(value) * (size and 1024 or 1),
				unit = size and "B" or nil,
				class = size and "data_size" or nil,
			}
		end
	end
	-- Counters of pages allocated: "numa_hit 46296742"
	for line in lunasense.lines(dir .. "/numastat") do
		local key, value = line:match("^(%S+)%s+(%d+)$")
		if not key then
			error("unexpected line in " .. dir .. "/numastat: " .. line)
		end
		if numastat_fields[key] then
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
