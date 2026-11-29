-- nfsd: NFS server throughput, threads, RPC and reply cache rates, rates of the main operations, all NFS versions summed
-- Source: /proc/net/rpc/nfsd
-- Settings
local nfsd_path = lunasense.setting("nfsd_path", "/proc/net/rpc/nfsd")
-- Main operations: position (from 0) in the proc2 / proc3 lines, NFSv4 operation number in proc4ops
local operations = lunasense.setting("operations", {
	{ "read", "reads", proc2 = 6, proc3 = 6, proc4ops = 25 },
	{ "write", "writes", proc2 = 8, proc3 = 7, proc4ops = 38 },
	{ "commit", "commits", proc3 = 21, proc4ops = 5 },
	{ "open", "opens", proc4ops = 18 },
	{ "getattr", "getattr", proc2 = 1, proc3 = 1, proc4ops = 9 },
	{ "setattr", "setattr", proc2 = 2, proc3 = 2, proc4ops = 34 },
	{ "lookup", "lookups", proc2 = 4, proc3 = 3, proc4ops = 15 },
	{ "access", "access", proc3 = 4, proc4ops = 3 },
	{ "create", "creates", proc2 = 9, proc3 = 8, proc4ops = 6 },
	{ "remove", "removes", proc2 = 10, proc3 = 12, proc4ops = 28 },
	{ "rename", "renames", proc2 = 11, proc3 = 14, proc4ops = 29 },
	{ "readdir", "directory reads", proc2 = 16, proc3 = 16, proc4ops = 26 },
})

local lines = {}
for line in lunasense.lines(nfsd_path) do
	local name, rest = line:match("^(%S+)%s+(.*)$")
	if name then
		local values = {}
		for value in rest:gmatch("%S+") do
			values[#values + 1] = tonumber(value)
		end
		lines[name] = values
	end
end

local function add_rate(field, label, counter, unit, class, digits)
	local id = lunasense.id("nfsd", field)
	lunasense.add{
		id = id,
		name = "NFS server " .. label,
		value = lunasense.round(lunasense.rate(id, counter), digits or 2),
		unit = unit or "/s",
		class = class,
	}
end

-- "rpc calls bad badfmt badauth badclnt"
local rpc = lines.rpc
if rpc then
	if #rpc < 2 then
		error("unexpected rpc line in " .. nfsd_path)
	end
	local io = lines.io or {}
	add_rate("read_bytes", "read", io[1], "B/s", "data_rate", 0)
	add_rate("write_bytes", "write", io[2], "B/s", "data_rate", 0)
	if lines.th and lines.th[1] then
		lunasense.add{ id = "nfsd_threads", name = "NFS server threads", value = lines.th[1] }
	end
	add_rate("rpc_calls", "RPC calls", rpc[1])
	add_rate("rpc_errors", "RPC errors", rpc[2])
	-- "rc hits misses nocache"
	local rc = lines.rc or {}
	add_rate("reply_cache_hits", "reply cache hits", rc[1])
	add_rate("reply_cache_misses", "reply cache misses", rc[2])

	-- "procN count v0 v1 ...": value at position p is values[p + 2]
	for _, operation in ipairs(operations) do
		local total = 0
		for _, version in ipairs{ "proc2", "proc3", "proc4ops" } do
			local values, position = lines[version], operation[version]
			if values and position and values[position + 2] then
				total = total + values[position + 2]
			end
		end
		add_rate(operation[1], operation[2], total)
	end
end
