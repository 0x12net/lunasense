-- xfs: main XFS operation rates per device (extents, block mapping, directory, inode, log, read/write calls)
-- Source: /sys/fs/xfs/<device>/stats/stats
-- Settings
local xfs_path = lunasense.setting("xfs_path", "/sys/fs/xfs")
-- Published counters: line name, position in the line, id and name (a subset of the 39 of node_exporter)
local counters = lunasense.setting("counters", {
	{ "extent_alloc", 1, "extents_allocated", "extents allocated" },
	{ "extent_alloc", 3, "extents_freed", "extents freed" },
	{ "blk_map", 1, "block_map_reads", "block map reads" },
	{ "blk_map", 2, "block_map_writes", "block map writes" },
	{ "dir", 1, "dir_lookups", "directory lookups" },
	{ "dir", 2, "dir_creates", "directory creates" },
	{ "dir", 3, "dir_removes", "directory removes" },
	{ "ig", 1, "inode_attempts", "inode attempts" },
	{ "ig", 4, "inode_misses", "inode misses" },
	{ "log", 1, "log_writes", "log writes" },
	{ "rw", 1, "write_calls", "write calls" },
	{ "rw", 2, "read_calls", "read calls" },
})

for _, device in ipairs(lunasense.list(xfs_path)) do
	local path = xfs_path .. "/" .. device .. "/stats/stats"
	local lines = {}
	local found = false
	for line in lunasense.lines(path) do
		local key, rest = line:match("^(%S+)%s+(.*)$")
		if key then
			local values = {}
			for value in rest:gmatch("%S+") do
				values[#values + 1] = tonumber(value)
			end
			lines[key] = values
			found = true
		end
	end
	if found then
		for _, counter in ipairs(counters) do
			local line, position, field, label = table.unpack(counter)
			local values = lines[line]
			if not values or not values[position] then
				error("unexpected format of " .. path .. ": no field " .. position .. " in " .. line)
			end
			local id = lunasense.id("xfs", device, field)
			lunasense.add{
				id = id,
				name = "XFS " .. device .. " " .. label,
				value = lunasense.round(lunasense.rate(id, values[position]), 2),
				unit = "/s",
			}
		end
	end
end
