-- hwmon: temperatures, fans, voltages, currents, power and energy of the hardware monitoring chips
-- Source: /sys/class/hwmon/hwmon*/{name,*_input,*_label,device/}, readlink for the chip device names

-- Settings
local hwmon_dir = lunasense.setting("hwmon_dir", "/sys/class/hwmon")
-- Lua patterns: chips (by chip id, e.g. "coretemp", "nvme_nvme0") and sensors
-- ("<chip>;<sensor>", e.g. "nct6775;fan3") to ignore. node_exporter has no filter by default.
local chip_exclude = lunasense.setting("chip_exclude", {})
local sensor_exclude = lunasense.setting("sensor_exclude", {})
local max_values = lunasense.setting("max_values", 1000)

-- Kind of sensor: unit, device class, scale from the sysfs unit, name of the kind.
local kinds = {
	temp = { unit = "°C", class = "temperature", scale = 1e-3, digits = 1, what = "temperature" },
	fan = { unit = "rpm", scale = 1, digits = 0, what = "fan" },
	["in"] = { unit = "V", class = "voltage", scale = 1e-3, digits = 3, what = "voltage" },
	cpu = { unit = "V", class = "voltage", scale = 1e-3, digits = 3, what = "core voltage" },
	curr = { unit = "A", class = "current", scale = 1e-3, digits = 3, what = "current" },
	power = { unit = "W", class = "power", scale = 1e-6, digits = 2, what = "power" },
	energy = { unit = "J", class = "energy", scale = 1e-6, digits = 1, what = "energy", total = true },
	humidity = { unit = "%", class = "humidity", scale = 1e-3, digits = 1, what = "humidity" },
	freq = { unit = "MHz", class = "frequency", scale = 1e-6, digits = 0, what = "frequency" },
}
-- Files holding the value of each kind, by preference: power meters have "average" or "input".
local inputs = { "input", "average" }

local function excluded(patterns, text)
	for _, pattern in ipairs(patterns) do
		if text:find(pattern) then
			return true
		end
	end
	return false
end

local function clean(text)
	return (text:lower():gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", ""))
end

-- Device path of a chip (`readlink -e <dir>/device`, empty without device), cached between runs: it never changes.
hwmon_device_cache = hwmon_device_cache or {}
local function device_path(dir)
	local cached = hwmon_device_cache[dir]
	if cached == nil then
		cached = (lunasense.run("readlink -e '" .. dir .. "/device'") or ""):gsub("%s+$", "")
		hwmon_device_cache[dir] = cached
	end
	return cached
end

-- Chip id from the device like node_exporter: "<bus>_<device>", e.g. "platform_coretemp_0".
local function device_name(dir)
	local path = device_path(dir)
	local bus, device = path:match("([^/]+)/([^/]+)$")
	if device and bus and clean(bus) ~= "" then
		return clean(bus) .. "_" .. clean(device)
	end
	return device and clean(device) or ""
end

-- Chips: the "name" file gives the readable id (coretemp, nvme, amdgpu...); chips sharing a
-- name are told apart with their device name, and then with the hwmonN directory.
local chips = {}
local name_counts = {}
for _, entry in ipairs(lunasense.list(hwmon_dir)) do
	if entry:match("^hwmon%d+$") then
		local dir = hwmon_dir .. "/" .. entry
		-- Old drivers keep their files, the name included, in device/
		local raw_name = ""
		for _, path in ipairs({ dir .. "/name", dir .. "/device/name" }) do
			local text = (lunasense.read(path) or ""):gsub("^%s+", ""):gsub("%s+$", "")
			if raw_name == "" then
				raw_name = text
			end
		end
		local name = clean(raw_name)
		chips[#chips + 1] = { dir = dir, entry = entry, name = name, raw_name = raw_name }
		name_counts[name] = (name_counts[name] or 0) + 1
	end
end
local ids_seen = {}
for _, chip in ipairs(chips) do
	local id = chip.name
	if id == "" then
		id = device_name(chip.dir)
	elseif name_counts[id] > 1 then
		-- "coretemp.1" gives "coretemp_1", "nvme0" gives "nvme_nvme0"
		local device = device_path(chip.dir):match("([^/]+)$")
		if device then
			device = clean(device)
			id = device:sub(1, #id + 1) == id .. "_" and device or (id .. "_" .. device)
		end
	end
	if id == "" or ids_seen[id] then
		id = (id ~= "" and id .. "_" or "") .. chip.entry
	end
	ids_seen[id] = true
	chip.id = id
	chip.label = chip.raw_name ~= "" and chip.raw_name or id
	if id ~= chip.name and chip.name ~= "" then
		chip.label = chip.label .. " " .. id:sub(#chip.name + 2)
	end
end

local used_ids = {}
for _, chip in ipairs(chips) do
	if #sensor.values >= max_values then
		break
	end
	if not excluded(chip_exclude, chip.id) then
		-- Sensor files are in the chip directory, or in device/ for old drivers.
		local sensors, order = {}, {}
		for _, dir in ipairs({ chip.dir, chip.dir .. "/device" }) do
			for _, file in ipairs(lunasense.list(dir)) do
				local kind, number, property = file:match("^(%a+)(%d+)_(%a+)$")
				if kind and kinds[kind] then
					local key = kind .. number
					local data = sensors[key]
					if not data then
						data = { kind = kind, number = tonumber(number), key = key }
						sensors[key] = data
						order[#order + 1] = data
					end
					data[property] = data[property] or (dir .. "/" .. file)
				end
			end
		end
		table.sort(order, function(a, b)
			if a.kind ~= b.kind then
				return a.kind < b.kind
			end
			return a.number < b.number
		end)

		for _, data in ipairs(order) do
			local kind = kinds[data.kind]
			local file
			for _, property in ipairs(inputs) do
				file = file or data[property]
			end
			local label = data.label and lunasense.read(data.label)
			if label and clean(label) == "" then
				label = nil
			end
			if file and not excluded(sensor_exclude, chip.id .. ";" .. data.key) and #sensor.values < max_values then
				local raw = lunasense.number(file)
				-- An unreadable or faulty sensor (EIO, ENODATA) gives no value.
				if raw and not (data.fault and lunasense.number(data.fault) == 1) then
					local id = lunasense.id("hwmon", chip.id, label and clean(label) or data.key)
					if used_ids[id] then
						id = lunasense.id("hwmon", chip.id, label and clean(label) or "", data.key)
					end
					used_ids[id] = true
					lunasense.add{
						id = id,
						name = chip.label .. " " .. (label or (kind.what .. " " .. data.number)),
						value = lunasense.round(raw * kind.scale, kind.digits),
						unit = kind.unit,
						class = kind.class,
						state_class = kind.total and "total_increasing" or nil,
					}
				end
			end
		end
	end
end
