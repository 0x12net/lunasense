-- textfile: samples of the Prometheus text format files written by other programs (cron jobs...)
-- Source: <directory>/*.prom

-- Settings
-- node_exporter --collector.textfile.directory (no default there; the usual one of its packages).
local directory = lunasense.setting("directory", "/var/lib/lunasense/textfile")
local max_values = lunasense.setting("max_values", 1000)

-- Each sample becomes a value: id from the metric name and labels, e.g.
-- `backup_age_seconds{job="db"} 3600` -> textfile_backup_age_seconds_job_db.
-- Counters (# TYPE ... counter) are published as rates per second, histogram buckets are skipped.
-- Units come from the name suffix (_bytes, _seconds, _celsius...). Timestamps are ignored.
local suffixes = {
	{ "_bytes", "B", "data_size" },
	{ "_seconds", "s", "duration" },
	{ "_celsius", "°C", "temperature" },
	{ "_volts", "V", "voltage" },
	{ "_amperes", "A", "current" },
	{ "_watts", "W", "power" },
	{ "_joules", "J", "energy" },
	{ "_hertz", "Hz", "frequency" },
	{ "_percent", "%" },
}

-- `a="x",b="y \"quoted\""` -> { {"a", "x"}, {"b", "y \"quoted\""} }, nil if malformed
local function parse_labels(text)
	local labels = {}
	local position = 1
	while true do
		position = text:find("[^%s,]", position)
		if not position then
			return labels
		end
		local name, after = text:match("^([%a_][%w_]*)%s*=%s*\"()", position)
		if not name then
			return nil
		end
		local value = {}
		position = after
		while true do
			local char = text:sub(position, position)
			if char == "" then
				return nil
			elseif char == "\\" then
				local escaped = text:sub(position + 1, position + 1)
				value[#value + 1] = escaped == "n" and "\n" or escaped
				position = position + 2
			elseif char == '"' then
				position = position + 1
				break
			else
				value[#value + 1] = char
				position = position + 1
			end
		end
		labels[#labels + 1] = { name, table.concat(value) }
	end
end

-- Ids of the values added after the samples
local fixed_ids = { "textfile_scrape_error", "textfile_error_files" }

local values = { NaN = 0 / 0, ["+Inf"] = math.huge, ["-Inf"] = -math.huge, Inf = math.huge }

-- One file: the samples, nil and a message when the format is wrong.
local function parse_file(path)
	local samples = {}
	local types = {}
	local number = 0
	for line in lunasense.lines(path) do
		number = number + 1
		local metric, family_type = line:match("^#%s*TYPE%s+(%S+)%s+(%a+)")
		if metric then
			types[metric] = family_type
		elseif line:match("%S") and not line:match("^%s*#") then
			local name, rest = line:match("^%s*([%a_:][%w_:]*)(.*)$")
			local labels = {}
			if name and rest:match("^%s*{") then
				local inside
				inside, rest = rest:match("^%s*{(.*)}(.*)$")
				labels = inside and parse_labels(inside)
			end
			local text = rest and rest:match("^%s+(%S+)")
			local value = text and (tonumber(text) or values[text])
			if not name or not labels or not value then
				return nil, path .. ":" .. number .. ": malformed line"
			end
			samples[#samples + 1] = { name = name, labels = labels, value = value }
		end
	end
	return samples, types
end

local files = {}
for _, file in ipairs(lunasense.list(directory)) do
	if file:match("%.prom$") then
		files[#files + 1] = file
	end
end

if #files > 0 then
	local error_files = {}
	-- The fixed values keep their ids: a metric with the same id is skipped
	local seen = {}
	for _, id in ipairs(fixed_ids) do
		seen[id] = true
	end
	for _, file in ipairs(files) do
		local samples, types = parse_file(directory .. "/" .. file)
		if not samples then
			-- Like node_exporter: a broken file is skipped and reported, the others are published.
			error_files[#error_files + 1] = file
		else
			for _, sample in ipairs(samples) do
				-- The family of name_bucket, name_sum and name_count of histograms and summaries
				-- (and of name_total of counters), unless the sample has its own # TYPE.
				local family = sample.name
				if not types[family] then
					for _, suffix in ipairs({ "_bucket", "_sum", "_count", "_total" }) do
						local base = sample.name:sub(1, -#suffix - 1)
						if sample.name:sub(-#suffix) == suffix and types[base] then
							family = base
						end
					end
				end
				local family_type = types[family] or "untyped"
				local aggregate = family_type == "summary" or family_type == "histogram"
				local parts = { "textfile", sample.name }
				local shown = {}
				for _, label in ipairs(sample.labels) do
					parts[#parts + 1] = label[1]
					parts[#parts + 1] = label[2]
					shown[#shown + 1] = label[1] .. "=\"" .. label[2] .. "\""
				end
				local id = lunasense.id(table.unpack(parts))
				local skip = (family_type == "histogram" and sample.name:sub(-7) == "_bucket")
					or seen[id] or #sensor.values >= max_values - #fixed_ids
					or sample.value ~= sample.value or sample.value == math.huge or sample.value == -math.huge
				if not skip then
					seen[id] = true
					local value, unit, class = sample.value, nil, nil
					local counter = family_type == "counter"
						or (aggregate and sample.name ~= family
							and (sample.name:match("_sum$") or sample.name:match("_count$")) ~= nil)
					local base = sample.name:gsub("_total$", "")
					for _, suffix in ipairs(suffixes) do
						if base:sub(-#suffix[1]) == suffix[1] then
							unit, class = suffix[2], suffix[3]
						end
					end
					if counter then
						-- Counters as rates: bytes give B/s, seconds give a percentage of time.
						value = lunasense.rate(id, sample.value)
						if unit == "B" then
							unit, class = "B/s", "data_rate"
						elseif unit == "s" then
							unit, class = "%", nil
							value = value and value * 100
						elseif unit == "J" then
							unit, class = "W", "power"
						else
							unit, class = "/s", nil
						end
						value = lunasense.round(value, 3)
					end
					lunasense.add{
						id = id,
						name = sample.name .. (#shown > 0 and ("{" .. table.concat(shown, ",") .. "}") or ""),
						value = value,
						unit = unit,
						class = class,
					}
				end
			end
		end
	end
	lunasense.add{ id = "textfile_scrape_error", name = "Textfile scrape error", value = #error_files > 0 }
	lunasense.add{
		id = "textfile_error_files",
		name = "Textfile files with errors",
		value = #error_files > 0 and table.concat(error_files, ", ") or "none",
	}
end
