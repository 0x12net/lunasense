-- pcidevice: identification, power state and PCIe link speed and width of the PCI devices
-- Source: /sys/bus/pci/devices/*/{uevent,power_state,current_link_speed,current_link_width,max_link_speed,max_link_width}

-- Settings
local pci_dir = "/sys/bus/pci/devices"
local max_values = 1000

-- Ids are not resolved to names (pci.ids is a 1.5 MB file, node_exporter does not either by default).
local function add(entry)
	if entry.value ~= nil and #sensor.values < max_values then
		lunasense.add(entry)
	end
end

-- "8.0 GT/s PCIe" -> 8, "Unknown" -> nil
local function speed(path)
	local text = lunasense.read(path)
	return text and tonumber(text:match("^%s*([%d.]+)"))
end

-- Link width 0 means an unknown or down link (bridges without device): no value.
local function width(path)
	local value = lunasense.number(path)
	return value ~= 0 and value or nil
end

for _, address in ipairs(lunasense.list(pci_dir)) do
	local dir = pci_dir .. "/" .. address
	local fields = {}
	for line in lunasense.lines(dir .. "/uevent") do
		local key, value = line:match("^([%w_]+)=(.*)$")
		if key then
			fields[key] = value
		end
	end
	-- The id from the address: segment, bus, device and function, e.g. pcidevice_0000_00_02_1
	local id = lunasense.id("pcidevice", address)
	local label = "PCI " .. address .. " "
	if fields.PCI_ID then
		-- "1AF4:1050 class 030000 (virtio-pci)", the class is "030000" or "30000" in uevent
		local class = fields.PCI_CLASS and string.format("%06x", tonumber(fields.PCI_CLASS, 16) or 0)
		local info = fields.PCI_ID:lower()
		if fields.PCI_SUBSYS_ID then
			info = info .. " subsystem " .. fields.PCI_SUBSYS_ID:lower()
		end
		if class then
			info = info .. " class " .. class
		end
		if fields.DRIVER then
			info = info .. " (" .. fields.DRIVER .. ")"
		end
		add{ id = id .. "_info", name = label .. "device", value = info }
	end
	-- D0 (on) to D3cold (off)
	add{ id = id .. "_power_state", name = label .. "power state", value = lunasense.read(dir .. "/power_state") }
	add{ id = id .. "_link_speed", name = label .. "link speed", value = speed(dir .. "/current_link_speed"), unit = "GT/s" }
	add{ id = id .. "_link_width", name = label .. "link width", value = width(dir .. "/current_link_width") }
	add{ id = id .. "_max_link_speed", name = label .. "max link speed", value = speed(dir .. "/max_link_speed"), unit = "GT/s" }
	add{ id = id .. "_max_link_width", name = label .. "max link width", value = width(dir .. "/max_link_width") }
end
