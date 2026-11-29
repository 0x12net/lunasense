-- lnstat: Linux network cache statistics (neighbour tables, conntrack, route cache), summed over the CPUs
-- Source: /proc/net/stat/*
-- Settings
local stat_dir = lunasense.setting("stat_dir", "/proc/net/stat")
-- Files to ignore (exact names); node_exporter reads them all.
local file_exclude = lunasense.setting("file_exclude", {})

local excluded = {}
for _, name in ipairs(file_exclude) do
	excluded[name] = true
end

for _, file_name in ipairs(lunasense.list(stat_dir)) do
	if not excluded[file_name] then
		local path = stat_dir .. "/" .. file_name
		-- A header with the field names, then one line of hexadecimal counters per CPU
		local columns
		local sums = {}
		local first = {}
		for line in lunasense.lines(path) do
			if not columns then
				columns = {}
				for name in line:gmatch("%S+") do
					columns[#columns + 1] = name
				end
			else
				local index = 0
				for word in line:gmatch("%S+") do
					index = index + 1
					local value = tonumber(word, 16)
					local name = columns[index]
					if value == nil or name == nil then
						error("unexpected line in " .. path .. ": " .. line)
					end
					sums[name] = (sums[name] or 0) + value
					if first[name] == nil then
						first[name] = value
					end
				end
			end
		end
		for _, column in ipairs(columns or {}) do
			if sums[column] then
				local id = lunasense.id("lnstat", file_name, column)
				if column == "entries" then
					-- Number of entries of the whole table, repeated on every CPU line: a gauge
					lunasense.add({ id = id, name = "Lnstat " .. file_name .. " entries", value = first[column] })
				else
					lunasense.add({
						id = id,
						name = "Lnstat " .. file_name .. " " .. column:gsub("_", " "),
						value = lunasense.round(lunasense.rate(id, sums[column]), 2),
						unit = "/s",
					})
				end
			end
		end
	end
end
