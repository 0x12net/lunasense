-- swap: size, used space and priority of each swap device or file
-- Source: /proc/swaps
-- Settings
local swaps_path = lunasense.setting("swaps_path", "/proc/swaps")

local header = true
for line in lunasense.lines(swaps_path) do
	if header then
		if not line:find("^Filename") then
			error("unexpected header in " .. swaps_path .. ": " .. line)
		end
		header = false
	else
		-- "/dev/zram0  partition  4194300  0  100": sizes in KiB.
		-- Spaces in a file name are written as \040.
		local device, kind, size, used, priority = line:match("^(%S+)%s+(%S+)%s+(%d+)%s+(%d+)%s+(%-?%d+)$")
		if not device then
			error("unexpected line in " .. swaps_path .. ": " .. line)
		end
		device = device:gsub("\\040", " ")
		local short = device:gsub("^/dev/", ""):gsub("^/", "")
		size, used = tonumber(size) * 1024, tonumber(used) * 1024
		lunasense.add{
			id = lunasense.id("swap", short, "size"),
			name = "Swap " .. short .. " size",
			value = size,
			unit = "B",
			class = "data_size",
		}
		lunasense.add{
			id = lunasense.id("swap", short, "used"),
			name = "Swap " .. short .. " used",
			value = used,
			unit = "B",
			class = "data_size",
		}
		if size > 0 then
			lunasense.add{
				id = lunasense.id("swap", short, "used_percent"),
				name = "Swap " .. short .. " used %",
				value = lunasense.round(100 * used / size, 1),
				unit = "%",
			}
		end
		lunasense.add{
			id = lunasense.id("swap", short, "priority"),
			name = "Swap " .. short .. " priority",
			value = tonumber(priority),
		}
		lunasense.add{ id = lunasense.id("swap", short, "type"), name = "Swap " .. short .. " type", value = kind }
	end
end
