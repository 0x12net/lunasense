-- dmmultipath: state, size and number of active and failed paths per device-mapper multipath device
-- Source: /sys/block/dm-*/{dm/uuid,dm/name,dm/suspended,size,slaves/*}, /sys/block/<path>/device/state
-- Settings
local sys_block_path = lunasense.setting("sys_block_path", "/sys/block")
-- At most this many multipath maps (5 values each), for hosts with hundreds of SAN LUNs
local max_maps = lunasense.setting("max_maps", 100)

local maps = 0
for _, dm in ipairs(lunasense.list(sys_block_path)) do
	local path = sys_block_path .. "/" .. dm
	local uuid = dm:find("^dm%-") and lunasense.read(path .. "/dm/uuid")
	-- Multipath maps have an "mpath-" uuid (LVM, crypt... maps do not)
	if uuid and uuid:find("^mpath%-") and maps < max_maps then
		maps = maps + 1
		local device = lunasense.read(path .. "/dm/name") or dm
		local function key(...)
			return lunasense.id("dmmultipath", device, ...)
		end
		local name = "Multipath " .. device
		local suspended = lunasense.number(path .. "/dm/suspended")
		lunasense.add{
			id = key("active"),
			name = name .. " active",
			value = suspended ~= nil and suspended == 0 or nil,
		}
		local sectors = lunasense.number(path .. "/size")
		lunasense.add{
			id = key("size"),
			name = name .. " size",
			value = sectors and sectors * 512,
			unit = "B",
			class = "data_size",
		}
		-- Paths: SCSI "running" or NVMe "live" are active, any other state is failed
		local paths, active = 0, 0
		for _, slave in ipairs(lunasense.list(path .. "/slaves")) do
			local state = lunasense.read(sys_block_path .. "/" .. slave .. "/device/state")
			paths = paths + 1
			if state == "running" or state == "live" then
				active = active + 1
			end
		end
		lunasense.add{ id = key("paths"), name = name .. " paths", value = paths }
		lunasense.add{ id = key("paths_active"), name = name .. " active paths", value = active }
		lunasense.add{ id = key("paths_failed"), name = name .. " failed paths", value = paths - active }
	end
end
