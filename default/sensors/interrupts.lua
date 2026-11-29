-- interrupts: hardware interrupts per second per IRQ, summed over the CPUs, MSI queues summed per device
-- Source: /proc/interrupts
-- Settings
local interrupts_path = lunasense.setting("interrupts_path", "/proc/interrupts")
-- Sum the MSI vectors of a device (nvme0q1, eth0-TxRx-3, virtio0-input.0...) into one value
-- (node_exporter publishes every vector on every CPU)
local group_msi_queues = lunasense.setting("group_msi_queues", true)
-- Safety limit on the number of values (machines with many devices)
local max_values = lunasense.setting("max_values", 300)

-- Device of an MSI queue vector: "nvme0q3" -> "nvme0", "i40e-eth0-TxRx-3" -> "i40e-eth0",
-- "mlx5_comp7@pci:0000:3b:00.0" -> "mlx5", "iwlwifi:queue_1" -> "iwlwifi"
local function queue_device(name)
	name = name:gsub("@.*$", "")
	local nvme = name:match("^(nvme%d+)q%d+$")
	if nvme then
		return nvme
	end
	local device = name:match("^(.-)[-_.:]%a*[-_.]?%d+$")
	if device and device ~= "" then
		return device
	end
	return name
end

local cpus
-- Values in the order of the file: { id, name, total }
local entries = {}
local groups = {}
for line in lunasense.lines(interrupts_path) do
	if not cpus then
		-- Header "CPU0 CPU1 ...": number of count columns
		cpus = 0
		for _ in line:gmatch("CPU%d+") do
			cpus = cpus + 1
		end
		if cpus == 0 then
			error("unexpected header in " .. interrupts_path .. ": " .. line)
		end
	else
		-- Numbers, x86 names (NMI, LOC...), ARM IPI0, s390 "I/O"
		local irq, rest = line:match("^%s*([^%s:]+):(.*)$")
		if not irq then
			error("unexpected line in " .. interrupts_path .. ": " .. line)
		end
		-- Up to `cpus` counts, then the chip, type and devices ("IO-APIC 1-edge i8042").
		-- ERR and MIS have a single count.
		local total, columns = 0, 0
		local position = 1
		while columns < cpus do
			local start, finish, count = rest:find("^%s+(%d+)", position)
			if not start then
				break
			end
			total = total + tonumber(count)
			columns = columns + 1
			position = finish + 1
		end
		local info = rest:sub(position):gsub("^%s+", ""):gsub("%s+", " ")
		local entry
		if irq:find("^%d+$") then
			-- Numbered IRQ: chip, type, then the devices
			local chip, devices = info:match("^(%S+)%s+%S+%s+(.+)$")
			if group_msi_queues and chip and chip:find("MSI") and not devices:find("[%s,]") then
				local device = queue_device(devices)
				entry = groups[device]
				if not entry then
					entry = { lunasense.id("interrupts", "msi", device), "Interrupts MSI " .. device, 0 }
					groups[device] = entry
					entries[#entries + 1] = entry
				end
				entry[3] = entry[3] + total
			else
				entry = { lunasense.id("interrupts", irq), "Interrupts " .. irq .. (devices and " " .. devices or ""), total }
				entries[#entries + 1] = entry
			end
		else
			entry = { lunasense.id("interrupts", irq), "Interrupts " .. irq .. (info ~= "" and " " .. info or ""), total }
			entries[#entries + 1] = entry
		end
	end
end

for index, entry in ipairs(entries) do
	if index > max_values then
		break
	end
	lunasense.add{
		id = entry[1],
		name = entry[2],
		value = lunasense.round(lunasense.rate(entry[1], entry[3]), 1),
		unit = "/s",
	}
end
