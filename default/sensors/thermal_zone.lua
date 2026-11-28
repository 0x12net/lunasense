-- thermal_zone: temperature of the thermal zones and state of the cooling devices
-- Source: /sys/class/thermal/thermal_zone*/{type,temp}, /sys/class/thermal/cooling_device*/{type,cur_state,max_state}

-- Settings
local thermal_dir = "/sys/class/thermal"
-- Cooling devices with max_state 0 cannot throttle (the "Processor" devices of most
-- machines, one per CPU): their state is always 0. node_exporter publishes them too.
local skip_unused_cooling = true
local max_values = 1000

local function add(entry)
	if #sensor.values < max_values then
		lunasense.add(entry)
	end
end

local zones, cooling = {}, {}
local type_counts = {}
for _, entry in ipairs(lunasense.list(thermal_dir)) do
	local zone = entry:match("^thermal_zone(%d+)$")
	local device = entry:match("^cooling_device(%d+)$")
	local dir = thermal_dir .. "/" .. entry
	if zone then
		local kind = lunasense.read(dir .. "/type") or "zone"
		zones[#zones + 1] = { number = tonumber(zone), dir = dir, type = kind }
		type_counts[kind] = (type_counts[kind] or 0) + 1
	elseif device then
		cooling[#cooling + 1] = { number = tonumber(device), dir = dir, type = lunasense.read(dir .. "/type") or "device" }
	end
end
local function by_number(a, b)
	return a.number < b.number
end
table.sort(zones, by_number)
table.sort(cooling, by_number)

-- Zones are named by their type (x86_pkg_temp, acpitz...), with their number when a type repeats.
for _, zone in ipairs(zones) do
	-- Reading temp fails (EINVAL, ENODATA) on disabled zones: no value.
	local temp = lunasense.number(zone.dir .. "/temp")
	if temp then
		local unique = type_counts[zone.type] == 1
		add{
			id = unique and lunasense.id("thermal_zone", zone.type) or lunasense.id("thermal_zone", zone.type, zone.number),
			name = "Thermal zone " .. zone.type .. (unique and "" or (" " .. zone.number)),
			value = lunasense.round(temp / 1000, 1),
			unit = "°C",
			class = "temperature",
		}
	end
end

for _, device in ipairs(cooling) do
	local current = lunasense.number(device.dir .. "/cur_state")
	local max = lunasense.number(device.dir .. "/max_state")
	if current and not (skip_unused_cooling and max == 0) then
		add{
			id = lunasense.id("thermal_zone", "cooling_device" .. device.number, "state"),
			name = "Cooling device " .. device.number .. " " .. device.type .. " state",
			value = current,
		}
		add{
			id = lunasense.id("thermal_zone", "cooling_device" .. device.number, "max_state"),
			name = "Cooling device " .. device.number .. " " .. device.type .. " max state",
			value = max,
		}
	end
end
