-- conntrack: netfilter connection tracking entries, limit and event rates
-- Source: /proc/sys/net/netfilter/nf_conntrack_{count,max}, /proc/net/stat/nf_conntrack
-- Settings
local netfilter_dir = lunasense.setting("netfilter_dir", "/proc/sys/net/netfilter")
local stat_path = lunasense.setting("stat_path", "/proc/net/stat/nf_conntrack")
-- Fields of the statistics file published as rates (summed over the CPUs)
local stat_fields = lunasense.setting("stat_fields", {
	{ "found", "found" },
	{ "invalid", "invalid" },
	{ "ignore", "ignored" },
	{ "insert", "inserts" },
	{ "insert_failed", "failed inserts" },
	{ "drop", "drops" },
	{ "early_drop", "early drops" },
	{ "search_restart", "search restarts" },
})

local count = lunasense.number(netfilter_dir .. "/nf_conntrack_count")
if count == nil then
	-- Module not loaded
	return
end
local limit = lunasense.number(netfilter_dir .. "/nf_conntrack_max")
lunasense.add({ id = "conntrack_entries", name = "Conntrack entries", value = count })
lunasense.add({ id = "conntrack_entries_limit", name = "Conntrack entries limit", value = limit })
if limit and limit > 0 then
	lunasense.add({
		id = "conntrack_usage",
		name = "Conntrack usage",
		value = lunasense.round(100 * count / limit, 2),
		unit = "%",
	})
end

-- One header line with the field names, then one line of hexadecimal counters per CPU
local columns
local sums = {}
for line in lunasense.lines(stat_path) do
	if not columns then
		columns = {}
		for name in line:gmatch("%S+") do
			columns[#columns + 1] = name
		end
		if columns[1] ~= "entries" then
			error("unexpected header in " .. stat_path .. ": " .. line)
		end
	else
		local index = 0
		for word in line:gmatch("%S+") do
			index = index + 1
			local value = tonumber(word, 16)
			local name = columns[index]
			if value == nil or name == nil then
				error("unexpected line in " .. stat_path .. ": " .. line)
			end
			sums[name] = (sums[name] or 0) + value
		end
	end
end

if columns then
	for _, field in ipairs(stat_fields) do
		local key, label = field[1], field[2]
		if sums[key] then
			lunasense.add({
				id = lunasense.id("conntrack", key),
				name = "Conntrack " .. label,
				value = lunasense.round(lunasense.rate(key, sums[key]), 2),
				unit = "/s",
			})
		end
	end
end
