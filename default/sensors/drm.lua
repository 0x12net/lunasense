-- drm: GPU usage and memory (VRAM, GTT) of the AMD graphics cards
-- Source: /sys/class/drm/card*/device/{uevent,gpu_busy_percent,mem_info_*,power_dpm_force_performance_level}

-- Settings
local drm_dir = lunasense.setting("drm_dir", "/sys/class/drm")

-- Like node_exporter, only the amdgpu driver: the other drivers have no such files.
local memories = {
	{ "vram", "VRAM" },
	{ "vis_vram", "visible VRAM" },
	{ "gtt", "GTT" },
}

for _, card in ipairs(lunasense.list(drm_dir)) do
	local device = drm_dir .. "/" .. card .. "/device"
	-- card1 only, not its connectors (card1-DP-1) nor the render nodes
	if card:match("^card%d+$") and (lunasense.read(device .. "/uevent") or ""):find("DRIVER=amdgpu", 1, true) then
		local label = "GPU " .. card .. " "
		lunasense.add{
			id = lunasense.id("drm", card, "busy"),
			name = label .. "busy",
			value = lunasense.number(device .. "/gpu_busy_percent"),
			unit = "%",
		}
		for _, memory in ipairs(memories) do
			local used = lunasense.number(device .. "/mem_info_" .. memory[1] .. "_used")
			local total = lunasense.number(device .. "/mem_info_" .. memory[1] .. "_total")
			lunasense.add{ id = lunasense.id("drm", card, memory[1], "used"), name = label .. memory[2] .. " used", value = used, unit = "B", class = "data_size" }
			lunasense.add{ id = lunasense.id("drm", card, memory[1], "size"), name = label .. memory[2] .. " size", value = total, unit = "B", class = "data_size" }
		end
		lunasense.add{ id = lunasense.id("drm", card, "memory_vendor"), name = label .. "memory vendor", value = lunasense.read(device .. "/mem_info_vram_vendor") }
		lunasense.add{
			id = lunasense.id("drm", card, "performance_level"),
			name = label .. "performance level",
			value = lunasense.read(device .. "/power_dpm_force_performance_level"),
		}
	end
end
