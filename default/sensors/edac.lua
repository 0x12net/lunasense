-- edac: correctable and uncorrectable memory errors per memory controller, csrow and channel
-- Source: /sys/devices/system/edac/mc/mc*/{ce_count,ue_count,ce_noinfo_count,ue_noinfo_count,csrow*/}

-- Settings
local edac_dir = lunasense.setting("edac_dir", "/sys/devices/system/edac/mc")
local max_values = lunasense.setting("max_values", 1000)

-- Error counts are published as totals (they only grow until the next boot), a deliberate
-- exception to the rule of rates for counters: a rate of rare events is almost always 0 and
-- would hide them.
local function add(id, name, value)
	if value and #sensor.values < max_values then
		lunasense.add{ id = id, name = name, value = value, state_class = "total_increasing" }
	end
end

-- Counter file of an existing directory: an unreadable or malformed one is an error, like node_exporter.
local function count(path)
	local value = lunasense.number(path)
	if value == nil then
		error("cannot read the error count " .. path)
	end
	return value
end

local function by_number(prefix)
	return function(a, b)
		return tonumber(a:sub(#prefix + 1)) < tonumber(b:sub(#prefix + 1))
	end
end

local controllers = {}
for _, entry in ipairs(lunasense.list(edac_dir)) do
	if entry:match("^mc%d+$") then
		controllers[#controllers + 1] = entry
	end
end
table.sort(controllers, by_number("mc"))

for _, controller in ipairs(controllers) do
	local dir = edac_dir .. "/" .. controller
	local label = "Memory controller " .. controller:sub(3) .. " "
	add(lunasense.id("edac", controller, "correctable"), label .. "correctable errors", count(dir .. "/ce_count"))
	add(lunasense.id("edac", controller, "uncorrectable"), label .. "uncorrectable errors", count(dir .. "/ue_count"))
	add(lunasense.id("edac", controller, "correctable_noinfo"), label .. "correctable errors without row", count(dir .. "/ce_noinfo_count"))
	add(lunasense.id("edac", controller, "uncorrectable_noinfo"), label .. "uncorrectable errors without row", count(dir .. "/ue_noinfo_count"))

	local csrows = {}
	local files = lunasense.list(dir)
	for _, entry in ipairs(files) do
		if entry:match("^csrow%d+$") then
			csrows[#csrows + 1] = entry
		end
	end
	table.sort(csrows, by_number("csrow"))
	for _, csrow in ipairs(csrows) do
		local row_dir = dir .. "/" .. csrow
		local row_label = label .. "csrow " .. csrow:sub(6) .. " "
		add(lunasense.id("edac", controller, csrow, "correctable"), row_label .. "correctable errors", count(row_dir .. "/ce_count"))
		add(lunasense.id("edac", controller, csrow, "uncorrectable"), row_label .. "uncorrectable errors", count(row_dir .. "/ue_count"))
		for _, file in ipairs(lunasense.list(row_dir)) do
			local channel = file:match("^ch(%d+)_ce_count$")
			if channel then
				local dimm = lunasense.read(row_dir .. "/ch" .. channel .. "_dimm_label")
				local channel_label = row_label .. "channel " .. channel .. (dimm and dimm ~= "" and (" (" .. dimm .. ")") or "") .. " "
				local channel_id = "ch" .. channel
				add(lunasense.id("edac", controller, csrow, channel_id, "correctable"), channel_label .. "correctable errors", count(row_dir .. "/" .. file))
				-- ch*_ue_count is missing on some drivers
				add(lunasense.id("edac", controller, csrow, channel_id, "uncorrectable"), channel_label .. "uncorrectable errors", lunasense.number(row_dir .. "/ch" .. channel .. "_ue_count"))
			end
		end
	end
end
