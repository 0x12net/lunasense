-- Helpers given to every sensor script as the `lunasense` table.
-- lunasense.list(path) and lunasense.time() are implemented by the daemon.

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

-- Change of a counter since the previous run with the same key, nil on the
-- first run or when the counter went back (reset, wrap).
function lunasense.delta(key, value)
	local last = previous[key]
	local now = lunasense.time()
	previous[key] = { value = value, time = now }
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

-- Adds a value to sensor.values.
-- lunasense.add{ id = "load1", name = "Load 1m", value = 0.42 }
function lunasense.add(entry)
	sensor.values[#sensor.values + 1] = entry
	return entry
end
