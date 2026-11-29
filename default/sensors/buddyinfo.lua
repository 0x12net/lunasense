-- buddyinfo: free memory blocks per NUMA node, zone and block size (order)
-- Source: /proc/buddyinfo
-- Settings
local buddyinfo_path = lunasense.setting("buddyinfo_path", "/proc/buddyinfo")

-- "Node 0, zone   Normal   3847   1530 ...": free blocks of 2^order pages, order 0 first
for line in lunasense.lines(buddyinfo_path) do
	local node, zone, counts = line:match("^Node%s+(%d+),%s+zone%s+(%S+)%s+(.*)$")
	if not node then
		error("unexpected line in " .. buddyinfo_path .. ": " .. line)
	end
	local order = 0
	for count in counts:gmatch("%d+") do
		lunasense.add{
			id = lunasense.id("buddyinfo", "node" .. node, zone, "order" .. order),
			name = "Free blocks node " .. node .. " " .. zone .. " order " .. order,
			value = tonumber(count),
		}
		order = order + 1
	end
end
