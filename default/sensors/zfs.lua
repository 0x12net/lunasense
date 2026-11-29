-- zfs: ARC size and hit rates, pool states, pool and dataset throughput
-- Source: /proc/spl/kstat/zfs/{arcstats,<pool>/state,<pool>/io,<pool>/objset-*}
-- Settings
local kstat_path = lunasense.setting("kstat_path", "/proc/spl/kstat/zfs")
-- Per dataset read/write rates (2 values per dataset)
local datasets = lunasense.setting("datasets", true)
-- At most this many datasets (2 values each): Docker or LXD on ZFS create one dataset per layer or container
local max_datasets = lunasense.setting("max_datasets", 100)

-- kstat "name type data" tables, after two header lines
local function kstat(path)
	local values = {}
	for line in lunasense.lines(path) do
		local name, kind, data = line:match("^(%S+)%s+(%d+)%s+(.*)$")
		if name and name ~= "name" then
			-- Type 7 is a string, the others numbers
			values[name] = kind == "7" and data or tonumber(data)
		end
	end
	return values
end

local function add_rate(id, name, counter, unit, class, digits)
	lunasense.add{
		id = id,
		name = name,
		value = lunasense.round(lunasense.rate(id, counter), digits),
		unit = unit,
		class = class,
	}
end

local arc = kstat(kstat_path .. "/arcstats")
if arc.size then
	for _, field in ipairs{ { "size", "ARC size" }, { "c", "ARC target size" }, { "c_max", "ARC max size" },
		{ "mru_size", "ARC MRU size" }, { "mfu_size", "ARC MFU size" } } do
		lunasense.add{
			id = lunasense.id("zfs", "arc", field[1]),
			name = "ZFS " .. field[2],
			value = arc[field[1]],
			unit = "B",
			class = "data_size",
		}
	end
	add_rate("zfs_arc_hits", "ZFS ARC hits", arc.hits, "/s", nil, 1)
	add_rate("zfs_arc_misses", "ZFS ARC misses", arc.misses, "/s", nil, 1)
	local hits = lunasense.delta("zfs_arc_hit_ratio_hits", arc.hits)
	local misses = lunasense.delta("zfs_arc_hit_ratio_misses", arc.misses)
	lunasense.add{
		id = "zfs_arc_hit_ratio",
		name = "ZFS ARC hit ratio",
		value = hits and misses and hits + misses > 0 and lunasense.round(100 * hits / (hits + misses), 1) or nil,
		unit = "%",
	}
	-- Level 2 ARC only when a cache device is used
	if (arc.l2_size or 0) > 0 then
		lunasense.add{ id = "zfs_l2arc_size", name = "ZFS L2ARC size", value = arc.l2_size, unit = "B", class = "data_size" }
		add_rate("zfs_l2arc_hits", "ZFS L2ARC hits", arc.l2_hits, "/s", nil, 1)
		add_rate("zfs_l2arc_misses", "ZFS L2ARC misses", arc.l2_misses, "/s", nil, 1)
	end
end

local dataset_count = 0
local dataset_ids = {}
for _, pool in ipairs(lunasense.list(kstat_path)) do
	local path = kstat_path .. "/" .. pool
	local state = lunasense.read(path .. "/state")
	if state then
		local function key(...)
			return lunasense.id("zfs", pool, ...)
		end
		lunasense.add{ id = key("state"), name = "ZFS pool " .. pool .. " state", value = state }

		-- Pool io (removed from OpenZFS 2.x): a header line and a line of values
		local header, values
		for line in lunasense.lines(path .. "/io") do
			if line:find("^nread") then
				header = line
			elseif header and not values then
				values = line
			end
		end
		if header and values then
			local io = {}
			local names = {}
			for name in header:gmatch("%S+") do
				names[#names + 1] = name
			end
			local index = 0
			for value in values:gmatch("%S+") do
				index = index + 1
				io[names[index] or ""] = tonumber(value)
			end
			add_rate(key("read"), "ZFS pool " .. pool .. " read", io.nread, "B/s", "data_rate")
			add_rate(key("write"), "ZFS pool " .. pool .. " write", io.nwritten, "B/s", "data_rate")
			add_rate(key("reads"), "ZFS pool " .. pool .. " reads", io.reads, "/s", nil, 2)
			add_rate(key("writes"), "ZFS pool " .. pool .. " writes", io.writes, "/s", nil, 2)
		end

		if datasets then
			for _, file in ipairs(lunasense.list(path)) do
				if file:find("^objset%-") and dataset_count < max_datasets then
					local objset = kstat(path .. "/" .. file)
					local dataset = objset.dataset_name
					if type(dataset) == "string" and objset.nread then
						dataset_count = dataset_count + 1
						local id = lunasense.id("zfs", "dataset", dataset)
						-- "tank/a.b" and "tank/a_b" give the same id: the objset number keeps the
						-- second one (and its rates) apart
						if dataset_ids[id] then
							id = lunasense.id(id, file:match("^objset%-(.*)$"))
						end
						dataset_ids[id] = true
						add_rate(id .. "_read", "ZFS dataset " .. dataset .. " read", objset.nread, "B/s", "data_rate")
						add_rate(id .. "_write", "ZFS dataset " .. dataset .. " write", objset.nwritten, "B/s", "data_rate")
					end
				end
			end
		end
	end
end
