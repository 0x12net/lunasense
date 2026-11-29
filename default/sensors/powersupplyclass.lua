-- powersupplyclass: state, charge, voltage, current and power of the batteries and power supplies
-- Source: /sys/class/power_supply/*/uevent

-- Settings
local power_supply_dir = lunasense.setting("power_supply_dir", "/sys/class/power_supply")
-- Lua pattern of the supplies to ignore (node_exporter: --collector.powersupply.ignored-supplies, "^$")
local ignored_supplies = lunasense.setting("ignored_supplies", "^$")

-- Numeric properties: uevent field, id, name, unit, device class, scale from the sysfs unit (µV, µA, µW, µWh, µAh).
local numbers = {
	{ "CAPACITY", "capacity", "capacity", "%" },
	{ "VOLTAGE_NOW", "voltage", "voltage", "V", "voltage", 1e-6, 3 },
	{ "CURRENT_NOW", "current", "current", "A", "current", 1e-6, 3 },
	{ "POWER_NOW", "power", "power", "W", "power", 1e-6, 2 },
	{ "ENERGY_NOW", "energy", "energy", "Wh", "energy_storage", 1e-6, 2 },
	{ "ENERGY_FULL", "energy_full", "energy full", "Wh", "energy_storage", 1e-6, 2 },
	{ "ENERGY_FULL_DESIGN", "energy_full_design", "energy full design", "Wh", "energy_storage", 1e-6, 2 },
	{ "CHARGE_NOW", "charge", "charge", "Ah", nil, 1e-6, 3 },
	{ "CHARGE_FULL", "charge_full", "charge full", "Ah", nil, 1e-6, 3 },
	{ "CHARGE_FULL_DESIGN", "charge_full_design", "charge full design", "Ah", nil, 1e-6, 3 },
	{ "CYCLE_COUNT", "cycle_count", "cycle count" },
	{ "TEMP", "temperature", "temperature", "°C", "temperature", 0.1, 1 },
	{ "TIME_TO_EMPTY_NOW", "time_to_empty", "time to empty", "s", "duration" },
	{ "TIME_TO_FULL_NOW", "time_to_full", "time to full", "s", "duration" },
}
-- Text properties.
local texts = {
	{ "STATUS", "status", "status" },
	{ "HEALTH", "health", "health" },
	{ "CAPACITY_LEVEL", "capacity_level", "capacity level" },
	{ "CHARGE_TYPE", "charge_type", "charge type" },
	{ "TECHNOLOGY", "technology", "technology" },
	{ "MODEL_NAME", "model", "model" },
}

for _, supply in ipairs(lunasense.list(power_supply_dir)) do
	if not supply:find(ignored_supplies) then
		local dir = power_supply_dir .. "/" .. supply
		local fields = {}
		for line in lunasense.lines(dir .. "/uevent") do
			local key, value = line:match("^POWER_SUPPLY_([%w_]+)=(.*)$")
			if key then
				fields[key] = value
			end
		end
		local kind = fields.TYPE or lunasense.read(dir .. "/type")
		local label = "Power supply " .. supply .. " "

		for _, field in ipairs({ { "ONLINE", "online" }, { "PRESENT", "present" } }) do
			local value = tonumber(fields[field[1]] or "")
			if value then
				-- online is 2 for some USB supplies ("online, programmable")
				lunasense.add{ id = lunasense.id("powersupplyclass", supply, field[2]), name = label .. field[2], value = value ~= 0 }
			end
		end
		for _, number in ipairs(numbers) do
			local value = tonumber(fields[number[1]] or "")
			if value then
				local class = number[5]
				if number[2] == "capacity" and kind == "Battery" then
					class = "battery"
				end
				lunasense.add{
					id = lunasense.id("powersupplyclass", supply, number[2]),
					name = label .. number[3],
					value = number[6] and lunasense.round(value * number[6], number[7]) or value,
					unit = number[4],
					class = class,
				}
			end
		end
		for _, text in ipairs(texts) do
			local value = fields[text[1]]
			if value and value ~= "" then
				lunasense.add{ id = lunasense.id("powersupplyclass", supply, text[2]), name = label .. text[3], value = value }
			end
		end
	end
end
