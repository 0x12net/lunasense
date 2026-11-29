-- nfs: NFS client RPC rates (calls, retransmissions) and rates of the main operations, all NFS versions summed
-- Source: /proc/net/rpc/nfs
-- Settings
local nfs_path = lunasense.setting("nfs_path", "/proc/net/rpc/nfs")
-- Main operations and their position (from 0) in the proc2 / proc3 / proc4 lines of the client
local operations = lunasense.setting("operations", {
	{ "read", "reads", proc2 = 6, proc3 = 6, proc4 = 1 },
	{ "write", "writes", proc2 = 8, proc3 = 7, proc4 = 2 },
	{ "commit", "commits", proc3 = 21, proc4 = 3 },
	{ "open", "opens", proc4 = 4 },
	{ "getattr", "getattr", proc2 = 1, proc3 = 1, proc4 = 18 },
	{ "setattr", "setattr", proc2 = 2, proc3 = 2, proc4 = 9 },
	{ "lookup", "lookups", proc2 = 4, proc3 = 3, proc4 = 19 },
	{ "access", "access", proc3 = 4, proc4 = 17 },
	{ "create", "creates", proc2 = 9, proc3 = 8, proc4 = 25 },
	{ "remove", "removes", proc2 = 10, proc3 = 12, proc4 = 21 },
	{ "rename", "renames", proc2 = 11, proc3 = 14, proc4 = 22 },
	{ "readdir", "directory reads", proc2 = 16, proc3 = 16, proc4 = 29 },
})

local lines = {}
for line in lunasense.lines(nfs_path) do
	local name, rest = line:match("^(%S+)%s+(.*)$")
	if name then
		local values = {}
		for value in rest:gmatch("%S+") do
			values[#values + 1] = tonumber(value)
		end
		lines[name] = values
	end
end

local function add_rate(field, label, counter)
	local id = lunasense.id("nfs", field)
	lunasense.add{
		id = id,
		name = "NFS client " .. label,
		value = lunasense.round(lunasense.rate(id, counter), 2),
		unit = "/s",
	}
end

-- "rpc calls retransmissions authrefresh"
local rpc = lines.rpc
if rpc then
	if #rpc < 3 then
		error("unexpected rpc line in " .. nfs_path)
	end
	add_rate("rpc_calls", "RPC calls", rpc[1])
	add_rate("rpc_retransmissions", "RPC retransmissions", rpc[2])
	add_rate("rpc_auth_refreshes", "RPC authentication refreshes", rpc[3])

	-- "procN count v0 v1 ...": operation at position p is values[p + 2]
	for _, operation in ipairs(operations) do
		local total = 0
		for _, version in ipairs{ "proc2", "proc3", "proc4" } do
			local values, position = lines[version], operation[version]
			if values and position and values[position + 2] then
				total = total + values[position + 2]
			end
		end
		add_rate(operation[1], operation[2], total)
	end
end
