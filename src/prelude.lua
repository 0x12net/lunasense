-- Helpers given to every sensor script as the `lunasense` table.
-- lunasense.list(path) and lunasense.time() are implemented by the daemon.

-- Settings of the script in the configuration (the keys of [sensors.<name>]
-- other than include and exclude), and the names asked by the script.
local settings, asked = ..., {}

local type_names = { table = "list or table", boolean = "boolean (true or false)" }

-- The setting `name` of the configuration, `default` if it is not set. A
-- value of another type than `default` is an error.
-- local device_exclude = lunasense.setting("device_exclude", { "^veth" })
function lunasense.setting(name, default)
	asked[name] = true
	local value = settings[name]
	if value == nil then
		return default
	end
	if default ~= nil and type(value) ~= type(default) then
		error(
			("setting %s: a %s is expected, not a %s"):format(
				name,
				type_names[type(default)] or type(default),
				type_names[type(value)] or type(value)
			),
			2
		)
	end
	return value
end

-- Content of a file without its trailing newlines, nil if it cannot be read.
function lunasense.read(path)
	local file = io.open(path, "r")
	if not file then
		return nil
	end
	local content = file:read("a")
	file:close()
	if not content then
		return nil
	end
	return (content:gsub("\n+$", ""))
end

-- Content of a file as a number, nil if it cannot be read or is not a number.
function lunasense.number(path)
	local content = lunasense.read(path)
	return content and tonumber((content:gsub("^%s+", ""):gsub("%s+$", "")))
end

-- Iterator on the lines of a file, empty if it cannot be read.
function lunasense.lines(path)
	local file = io.open(path, "r")
	if not file then
		return function()
			return nil
		end
	end
	return file:lines()
end

-- Output of a shell command, nil if it cannot run or fails.
function lunasense.run(command)
	local process = io.popen(command .. " 2>/dev/null")
	if not process then
		return nil
	end
	local output = process:read("a")
	local ok = process:close()
	if not ok then
		return nil
	end
	return output
end

-- An identifier from its parts: lower case, characters other than letters,
-- digits, '-' and '_' replaced by '_', parts joined by '_'.
-- lunasense.id("disk", "nvme0n1p1", "read") == "disk_nvme0n1p1_read"
function lunasense.id(...)
	local parts = {}
	for _, part in ipairs({ ... }) do
		parts[#parts + 1] = (tostring(part):lower():gsub("[^%w_-]", "_"))
	end
	return table.concat(parts, "_")
end

-- Kept between the runs of the script.
local previous = {}

-- Number of the current run of the script.
local run = 0

-- A counter not used during this number of runs is forgotten: its device is
-- gone (container, USB disk, VPN interface...). Without it the state would
-- grow forever on machines where devices come and go.
local KEEP_RUNS = 3

-- Keys already used in each run (the sensor table is new on each run).
local used = setmetatable({}, { __mode = "k" })

-- Change of a counter since the previous run with the same key, nil on the
-- first run or when the counter went back (reset, wrap). A key used again in
-- the same run is another counter: two devices with the same id after
-- lunasense.id() keep their own state, in the order they come.
function lunasense.delta(key, value)
	local keys = used[sensor]
	if not keys then
		keys = {}
		used[sensor] = keys
	end
	local count = (keys[key] or 0) + 1
	keys[key] = count
	if count > 1 then
		key = key .. "\0" .. count
	end
	local last = previous[key]
	local now = lunasense.time()
	previous[key] = { value = value, time = now, run = run }
	if value == nil or last == nil or value < last.value then
		return nil, nil
	end
	return value - last.value, now - last.time
end

-- Per second rate of a counter since the previous run with the same key,
-- nil on the first run or when the counter went back.
function lunasense.rate(key, value)
	local delta, elapsed = lunasense.delta(key, value)
	if delta == nil or elapsed <= 0 then
		return nil
	end
	return delta / elapsed
end

-- Percentage of `part` in `total`, both counters, since the previous run:
-- the CPU time spent in a mode for example. nil on the first run.
function lunasense.ratio(key, part, total)
	local part_delta = lunasense.delta(key .. "\0part", part)
	local total_delta = lunasense.delta(key .. "\0total", total)
	if part_delta == nil or total_delta == nil or total_delta <= 0 then
		return nil
	end
	return 100 * part_delta / total_delta
end

-- `value` rounded to `digits` decimals (0 by default), nil stays nil.
function lunasense.round(value, digits)
	if value == nil then
		return nil
	end
	local factor = 10 ^ (digits or 0)
	return math.floor(value * factor + 0.5) / factor
end

-- Ids already added to each sensor.values table (a new one on each run).
local added = setmetatable({}, { __mode = "k" })

-- Units of the published sizes and data rates. Scripts give bytes ("B",
-- class data_size) and bytes per second ("B/s", class data_rate):
-- lunasense.add converts them. A script can change these defaults (the
-- network ones use MB), the configuration of any sensor too, with the
-- settings size_unit and rate_unit.
lunasense.size_unit = "GB"
lunasense.rate_unit = "MB/s"

local sizes = {
	B = 1, kB = 1e3, MB = 1e6, GB = 1e9, TB = 1e12,
	KiB = 2 ^ 10, MiB = 2 ^ 20, GiB = 2 ^ 30, TiB = 2 ^ 40,
}
local rates = {
	["B/s"] = 1, ["kB/s"] = 1e3, ["MB/s"] = 1e6, ["GB/s"] = 1e9,
	["KiB/s"] = 2 ^ 10, ["MiB/s"] = 2 ^ 20, ["GiB/s"] = 2 ^ 30,
}
-- Always known settings: asked only when a value has such a unit.
local unit_settings = { size_unit = true, rate_unit = true }

local function convert(entry, units, setting, default)
	local unit = lunasense.setting(setting, default)
	local factor = units[unit]
	if not factor then
		local names = {}
		for name in pairs(units) do
			names[#names + 1] = name
		end
		table.sort(names)
		error(("setting %s: unknown unit %s, use one of: %s"):format(setting, unit, table.concat(names, ", ")), 3)
	end
	if factor ~= 1 and type(entry.value) == "number" then
		entry.value = entry.value / factor
		-- Sizes to 3 decimals (1 MB of a GB); rates keep the 6 decimals of the
		-- daemon, so that a low traffic does not show 0 MB/s.
		if units == sizes then
			entry.value = lunasense.round(entry.value, 3)
		end
	end
	entry.unit = unit
end

-- Adds a value to sensor.values. An id already added gets a suffix (_2,
-- _3, ...): two devices can give the same id after lunasense.id().
-- lunasense.add{ id = "load1", name = "Load 1m", value = 0.42 }
function lunasense.add(entry)
	if entry.unit == "B" and entry.class == "data_size" then
		convert(entry, sizes, "size_unit", lunasense.size_unit)
	elseif entry.unit == "B/s" and entry.class == "data_rate" then
		convert(entry, rates, "rate_unit", lunasense.rate_unit)
	end
	local values = sensor.values
	local ids = added[values]
	if not ids then
		ids = {}
		added[values] = ids
	end
	local id = entry.id
	if type(id) == "string" then
		if ids[id] then
			local n = 2
			while ids[id .. "_" .. n] do
				n = n + 1
			end
			id = id .. "_" .. n
			entry.id = id
		end
		ids[id] = true
	end
	values[#values + 1] = entry
	return entry
end

-- Called by the daemon after each run of the script, not given to it.
-- Returns an error for the settings of the configuration the script does
-- not know, after a successful run.
return function(ok)
	run = run + 1
	for key, entry in pairs(previous) do
		if run - entry.run > KEEP_RUNS then
			previous[key] = nil
		end
	end

	if not ok then
		return nil
	end
	local unknown, known = {}, {}
	for name in pairs(settings) do
		if not asked[name] and not unit_settings[name] then
			unknown[#unknown + 1] = name
		end
	end
	if #unknown == 0 then
		return nil
	end
	for name in pairs(asked) do
		known[#known + 1] = name
	end
	table.sort(unknown)
	table.sort(known)
	return ("unknown setting %s in the configuration, the settings of this sensor are: %s"):format(
		table.concat(unknown, ", "),
		#known > 0 and table.concat(known, ", ") or "none"
	)
end
