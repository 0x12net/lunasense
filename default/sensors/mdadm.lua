-- mdadm: state, disks (active, failed, spare, required, degraded), size and sync progress per software RAID device
-- Source: /proc/mdstat, /sys/block/<md>/md/degraded
-- Settings
local mdstat_path = "/proc/mdstat"
local sys_block_path = "/sys/block"

local lines = {}
for line in lunasense.lines(mdstat_path) do
	lines[#lines + 1] = line
end

-- RAID personalities from the first line, to tell "raid1" from a component device
local personalities = {}
for index, line in ipairs(lines) do
	if line:find("^Personalities :") then
		for personality in line:gmatch("%[([^%]]+)%]") do
			personalities[personality] = true
		end
	end
	-- "md0 : active raid1 sdb1[1] sda1[0]"
	local device, rest = line:match("^(md[%w_]+)%s*:%s*(.*)$")
	if device then
		local words = {}
		for word in rest:gmatch("%S+") do
			words[#words + 1] = word
		end
		local state = words[1]
		if not state then
			error("unexpected line in " .. mdstat_path .. ": " .. line)
		end
		local status = lines[index + 1] or ""
		local blocks = tonumber(status:match("^%s*(%d+) blocks"))
		if not blocks then
			error("unexpected status line in " .. mdstat_path .. " for " .. device .. ": " .. status)
		end
		local failed = select(2, line:gsub("%(F%)", ""))
		local spare = select(2, line:gsub("%(S%)", ""))
		local active, required
		if rest:find("raid0") or rest:find("linear") then
			-- No redundancy: every component is active
			required = select(2, rest:gsub("%[", ""))
			active = required
		elseif state == "inactive" then
			active, required = 0, 0
		else
			local total, up = status:match("%[(%d+)/(%d+)%]%s+%[[U_]+%]")
			if not total then
				error("unexpected status line in " .. mdstat_path .. " for " .. device .. ": " .. status)
			end
			active, required = tonumber(up), tonumber(total)
		end
		-- Optional bitmap line, then the sync line: "[=>....]  recovery =  8.5% (16775552/195310144) ..."
		local sync = lines[index + 2] or ""
		if sync:find("bitmap") then
			sync = lines[index + 3] or ""
		end
		local synced = 100
		local activity
		for _, name in ipairs{ "recovery", "reshape", "check", "resync" } do
			if not activity and sync:find(name) then
				activity = name
			end
		end
		if activity then
			state = ({ recovery = "recovering", reshape = "reshaping", check = "checking", resync = "resyncing" })[activity]
			if sync:find("PENDING") or sync:find("DELAYED") then
				synced = 0
			else
				local done, total = sync:match("%((%d+)/(%d+)%)")
				if not done then
					error("unexpected sync line in " .. mdstat_path .. " for " .. device .. ": " .. sync)
				end
				synced = tonumber(total) > 0 and 100 * tonumber(done) / tonumber(total) or 0
			end
		end
		local function key(field)
			return lunasense.id("mdadm", device, field)
		end
		local name = "RAID " .. device
		lunasense.add{ id = key("state"), name = name .. " state", value = state }
		lunasense.add{ id = key("disks_active"), name = name .. " active disks", value = active }
		lunasense.add{ id = key("disks_failed"), name = name .. " failed disks", value = failed }
		lunasense.add{ id = key("disks_spare"), name = name .. " spare disks", value = spare }
		lunasense.add{ id = key("disks_required"), name = name .. " required disks", value = required }
		-- Kernel count of missing disks (RAID levels with redundancy only)
		local degraded = lunasense.number(sys_block_path .. "/" .. device .. "/md/degraded")
		if degraded then
			lunasense.add{ id = key("degraded"), name = name .. " degraded disks", value = degraded }
		end
		-- mdstat blocks are 1 KiB
		lunasense.add{ id = key("size"), name = name .. " size", value = blocks * 1024, unit = "B", class = "data_size" }
		lunasense.add{
			id = key("synced"),
			name = name .. " synced",
			value = lunasense.round(synced, 1),
			unit = "%",
		}
	end
end
