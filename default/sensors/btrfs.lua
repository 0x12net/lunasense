-- btrfs: space allocation per block group type, commits, device sizes and device errors per Btrfs filesystem
-- Source: /sys/fs/btrfs/<uuid>/{label,allocation,commit_stats,devices,devinfo}
-- Settings
local btrfs_path = lunasense.setting("btrfs_path", "/sys/fs/btrfs")
local block_group_types = lunasense.setting("block_group_types", { "data", "metadata", "system" })

-- "key value" lines (commit_stats, devinfo/<id>/error_stats)
local function key_values(path)
	local values = {}
	for line in lunasense.lines(path) do
		local key, value = line:match("^(%S+)%s+(%d+)$")
		if key then
			values[key] = tonumber(value)
		end
	end
	return values
end

for _, uuid in ipairs(lunasense.list(btrfs_path)) do
	local fs = btrfs_path .. "/" .. uuid
	-- Filesystems are directories named by their UUID ("features" is not one)
	if uuid:find("^%x+%-%x+%-%x+%-%x+%-%x+$") then
		-- Ids from the UUID prefix: labels may repeat (cloned or backup disks); the label is in the names.
		local short = uuid:sub(1, 8)
		local label = lunasense.read(fs .. "/label")
		if label == nil or label == "" then
			label = short
		end
		local function key(...)
			return lunasense.id("btrfs", short, ...)
		end
		local name = "Btrfs " .. label

		lunasense.add{
			id = key("global_rsv_size"),
			name = name .. " global reserve size",
			value = lunasense.number(fs .. "/allocation/global_rsv_size"),
			unit = "B",
			class = "data_size",
		}
		for _, group in ipairs(block_group_types) do
			local allocation = fs .. "/allocation/" .. group
			local size = lunasense.number(allocation .. "/total_bytes")
			if size then
				lunasense.add{
					id = key(group, "size"),
					name = name .. " " .. group .. " size",
					value = size,
					unit = "B",
					class = "data_size",
				}
				lunasense.add{
					id = key(group, "used"),
					name = name .. " " .. group .. " used",
					value = lunasense.number(allocation .. "/bytes_used"),
					unit = "B",
					class = "data_size",
				}
				lunasense.add{
					id = key(group, "reserved"),
					name = name .. " " .. group .. " reserved",
					value = lunasense.number(allocation .. "/bytes_reserved"),
					unit = "B",
					class = "data_size",
				}
			end
		end

		local commits = key_values(fs .. "/commit_stats")
		if commits.commits then
			lunasense.add{
				id = key("commits"),
				name = name .. " commits",
				value = lunasense.round(lunasense.rate(key("commits"), commits.commits), 2),
				unit = "/s",
			}
			lunasense.add{
				id = key("last_commit"),
				name = name .. " last commit duration",
				value = commits.last_commit_ms,
				unit = "ms",
				class = "duration",
			}
			lunasense.add{
				id = key("max_commit"),
				name = name .. " max commit duration",
				value = commits.max_commit_ms,
				unit = "ms",
				class = "duration",
			}
			-- Milliseconds spent in commits per second, as a percentage of time
			local commit_time = lunasense.rate(key("commit_time"), commits.total_commit_ms)
			lunasense.add{
				id = key("commit_time"),
				name = name .. " commit time",
				value = commit_time and lunasense.round(commit_time / 10, 2),
				unit = "%",
			}
		end

		-- Devices: sizes in 512 byte sectors
		for _, device in ipairs(lunasense.list(fs .. "/devices")) do
			local sectors = lunasense.number(fs .. "/devices/" .. device .. "/size")
			if sectors then
				lunasense.add{
					id = key(device, "size"),
					name = name .. " device " .. device .. " size",
					value = sectors * 512,
					unit = "B",
					class = "data_size",
				}
			end
		end

		-- Device error counters (kernel 5.14+), per device id: kept as totals, errors are rare events
		for _, devid in ipairs(lunasense.list(fs .. "/devinfo")) do
			local errors = key_values(fs .. "/devinfo/" .. devid .. "/error_stats")
			for _, kind in ipairs{ "write", "read", "flush", "corruption", "generation" } do
				local count = errors[kind .. "_errs"]
				if count then
					lunasense.add{
						id = key("dev" .. devid, kind, "errors"),
						name = name .. " device " .. devid .. " " .. kind .. " errors",
						value = count,
						state_class = "total_increasing",
					}
				end
			end
		end
	end
end
