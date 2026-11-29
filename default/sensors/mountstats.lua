-- mountstats: per NFS mount point: throughput, operations per second, READ and WRITE rates and round trip times, timeouts
-- Source: /proc/self/mountstats
-- Settings
local mountstats_path = lunasense.setting("mountstats_path", "/proc/self/mountstats")
-- Filesystem types with statistics
local fs_types = lunasense.setting("fs_types", { nfs = true, nfs4 = true })
-- Lua patterns of mount points to ignore: Kubernetes volumes (node_exporter has no such default)
local mount_exclude = lunasense.setting("mount_exclude", { "^/var/lib/kubelet/" })
-- At most this many mounts (8 values each), e.g. with automounted home directories
local max_mounts = lunasense.setting("max_mounts", 50)

-- Mount points escape spaces, tabs, newlines and backslashes as \ooo
local function unescape(text)
	return (text:gsub("\\(%d%d%d)", function(octal)
		return string.char(tonumber(octal, 8))
	end))
end

local mounts = {}
local current
for line in lunasense.lines(mountstats_path) do
	local mount_point, fs_type = line:match("^device .- mounted on (.-) with fstype (%S+)")
	if mount_point then
		current = nil
		mount_point = unescape(mount_point)
		local excluded = false
		for _, pattern in ipairs(mount_exclude) do
			excluded = excluded or mount_point:find(pattern) ~= nil
		end
		if fs_types[fs_type] and line:find("statvers=") and not excluded and #mounts < max_mounts then
			current = { mount_point = mount_point, ops = {} }
			mounts[#mounts + 1] = current
		end
	elseif current then
		-- "bytes: normalread normalwrite directread directwrite serverread serverwrite readpages writepages"
		local bytes = line:match("^%s+bytes:%s+(.*)$")
		if bytes then
			local values = {}
			for value in bytes:gmatch("%d+") do
				values[#values + 1] = tonumber(value)
			end
			if #values < 6 then
				error("unexpected bytes line in " .. mountstats_path .. ": " .. line)
			end
			current.server_read, current.server_write = values[5], values[6]
		else
			-- Per operation: "READ: ops transmissions timeouts bytes_sent bytes_received queue_ms rtt_ms execute_ms"
			local operation, rest = line:match("^%s+([%u_%d]+):%s+(%d.*)$")
			if operation then
				local values = {}
				for value in rest:gmatch("%d+") do
					values[#values + 1] = tonumber(value)
				end
				current.ops[operation] = values
			end
		end
	end
end

local ids = {}
for _, mount in ipairs(mounts) do
	local base = lunasense.id("mountstats", mount.mount_point == "/" and "root" or mount.mount_point:sub(2))
	-- The same mount point can be listed twice (mounted over): keep the ids unique
	if ids[base] then
		local count = 2
		while ids[base .. "_" .. count] do
			count = count + 1
		end
		base = base .. "_" .. count
	end
	ids[base] = true
	local name = "NFS " .. mount.mount_point

	local function add_rate(field, label, counter, unit, class, digits)
		local id = base .. "_" .. field
		lunasense.add{
			id = id,
			name = name .. " " .. label,
			value = lunasense.round(lunasense.rate(id, counter), digits),
			unit = unit,
			class = class,
		}
	end
	add_rate("read", "read", mount.server_read, "B/s", "data_rate")
	add_rate("write", "write", mount.server_write, "B/s", "data_rate")

	local operations, timeouts = 0, 0
	for _, values in pairs(mount.ops) do
		operations = operations + (values[1] or 0)
		timeouts = timeouts + (values[3] or 0)
	end
	add_rate("operations", "operations", operations, "/s", nil, 2)
	add_rate("timeouts", "major timeouts", timeouts, "/s", nil, 2)

	for _, operation in ipairs{ "READ", "WRITE" } do
		local values = mount.ops[operation]
		if values and #values >= 8 then
			local lower = operation:lower()
			add_rate(lower .. "s", lower .. " operations", values[1], "/s", nil, 2)
			-- Average round trip time of the operations of the last period
			local ops = lunasense.delta(base .. "_" .. lower .. "_rtt_ops", values[1])
			local rtt = lunasense.delta(base .. "_" .. lower .. "_rtt_ms", values[7])
			lunasense.add{
				id = base .. "_" .. lower .. "_rtt",
				name = name .. " " .. lower .. " round trip time",
				value = ops and rtt and ops > 0 and lunasense.round(rtt / ops, 2) or nil,
				unit = "ms",
				class = "duration",
			}
		end
	end
end
