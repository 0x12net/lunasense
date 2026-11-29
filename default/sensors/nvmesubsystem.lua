-- nvmesubsystem: NVMe-oF / multipath subsystems: I/O policy, number of controller paths and live paths, state per path
-- Source: /sys/class/nvme-subsystem/<subsystem>/{model,iopolicy,nvme*/state}
-- Settings
local subsystem_path = lunasense.setting("subsystem_path", "/sys/class/nvme-subsystem")

-- Kernel controller states, others are "unknown" (like node_exporter)
local known_states = {
	live = "live", connecting = "connecting", resetting = "resetting", dead = "dead",
	deleting = "deleting", ["deleting (no IO)"] = "deleting", new = "new",
}

local function trimmed(path)
	local text = lunasense.read(path)
	return text and text:match("^%s*(.-)%s*$")
end

for _, subsystem in ipairs(lunasense.list(subsystem_path)) do
	local path = subsystem_path .. "/" .. subsystem
	-- "nvme-subsys0" -> nvmesubsystem_subsys0_...
	local short = subsystem:gsub("^nvme%-", "")
	local function key(...)
		return lunasense.id("nvmesubsystem", short, ...)
	end
	local name = "NVMe subsystem " .. subsystem
	local paths, live = 0, 0
	local controllers = {}
	for _, controller in ipairs(lunasense.list(path)) do
		local raw = controller:find("^nvme%d+$") and trimmed(path .. "/" .. controller .. "/state")
		if raw then
			local state = known_states[raw] or "unknown"
			paths = paths + 1
			if state == "live" then
				live = live + 1
			end
			controllers[#controllers + 1] = { controller, state }
		end
	end
	local model = trimmed(path .. "/model")
	if model or paths > 0 then
		lunasense.add{ id = key("model"), name = name .. " model", value = model }
		lunasense.add{ id = key("iopolicy"), name = name .. " I/O policy", value = trimmed(path .. "/iopolicy") }
		lunasense.add{ id = key("paths"), name = name .. " paths", value = paths }
		lunasense.add{ id = key("paths_live"), name = name .. " live paths", value = live }
		for _, entry in ipairs(controllers) do
			lunasense.add{
				id = key(entry[1], "state"),
				name = name .. " " .. entry[1] .. " state",
				value = entry[2],
			}
		end
	end
end
