-- nvme: model, serial, firmware and state per NVMe controller, size and used space per namespace
-- Source: /sys/class/nvme/<controller>/{model,serial,firmware_rev,state,<namespace>/{size,nuse,queue/logical_block_size}}
-- Settings
local nvme_path = lunasense.setting("nvme_path", "/sys/class/nvme")
-- Reading nuse makes the kernel query the controller (node_exporter --collector.nvme.namespace-usage)
local namespace_usage = lunasense.setting("namespace_usage", true)

local function trimmed(path)
	local text = lunasense.read(path)
	return text and text:match("^%s*(.-)%s*$")
end

for _, controller in ipairs(lunasense.list(nvme_path)) do
	local path = nvme_path .. "/" .. controller
	local state = trimmed(path .. "/state")
	if state then
		local function key(...)
			return lunasense.id("nvme", controller, ...)
		end
		local name = "NVMe " .. controller
		lunasense.add{ id = key("state"), name = name .. " state", value = state }
		lunasense.add{ id = key("model"), name = name .. " model", value = trimmed(path .. "/model") }
		lunasense.add{ id = key("serial"), name = name .. " serial", value = trimmed(path .. "/serial") }
		lunasense.add{ id = key("firmware"), name = name .. " firmware", value = trimmed(path .. "/firmware_rev") }

		-- Namespaces: nvme0n1, nvme0c0n1 (multipath controller view)
		for _, namespace in ipairs(lunasense.list(path)) do
			local namespace_path = path .. "/" .. namespace
			-- The block layer reports the size in 512 byte sectors
			local sectors = namespace:find("^nvme%d+c?%d*n%d+$") and lunasense.number(namespace_path .. "/size")
			if sectors then
				local size = sectors * 512
				local nsid = namespace:match("n(%d+)$")
				local namespace_name = name .. " namespace " .. nsid
				lunasense.add{
					id = key("ns" .. nsid, "size"),
					name = namespace_name .. " size",
					value = size,
					unit = "B",
					class = "data_size",
				}
				-- nuse is in logical blocks (kernel 6.8+)
				local used_blocks = namespace_usage and lunasense.number(namespace_path .. "/nuse")
				local block_size = lunasense.number(namespace_path .. "/queue/logical_block_size")
				if used_blocks and block_size then
					local used = used_blocks * block_size
					lunasense.add{
						id = key("ns" .. nsid, "used"),
						name = namespace_name .. " used",
						value = used,
						unit = "B",
						class = "data_size",
					}
					lunasense.add{
						id = key("ns" .. nsid, "used_percent"),
						name = namespace_name .. " used %",
						value = size > 0 and lunasense.round(100 * used / size, 1) or nil,
						unit = "%",
					}
				end
			end
		end
	end
end
