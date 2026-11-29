-- ksmd: kernel samepage merging state, shared pages and full scan rate
-- Source: /sys/kernel/mm/ksm
-- Settings
local ksm_dir = lunasense.setting("ksm_dir", "/sys/kernel/mm/ksm")

-- Files read by node_exporter: file, name, kind (gauge or rate)
local files = {
	{ "run", "run", "gauge" },
	{ "pages_shared", "pages shared", "gauge" },
	{ "pages_sharing", "pages sharing", "gauge" },
	{ "pages_unshared", "pages unshared", "gauge" },
	{ "pages_volatile", "pages volatile", "gauge" },
	{ "pages_to_scan", "pages to scan", "gauge" },
	{ "sleep_millisecs", "sleep", "ms" },
	{ "merge_across_nodes", "merge across nodes", "gauge" },
	{ "full_scans", "full scans", "rate" },
}

for _, file in ipairs(files) do
	local value = lunasense.number(ksm_dir .. "/" .. file[1])
	if value then
		local id = lunasense.id("ksmd", file[1])
		local entry = { id = id, name = "KSM " .. file[2], value = value }
		if file[3] == "rate" then
			entry.value = lunasense.round(lunasense.rate(id, value), 3)
			entry.unit = "/s"
		elseif file[3] == "ms" then
			entry.unit = "ms"
			entry.class = "duration"
		end
		lunasense.add(entry)
	end
end
