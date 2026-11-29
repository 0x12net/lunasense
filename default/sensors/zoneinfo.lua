-- zoneinfo: memory pages per NUMA node and zone (free, watermarks, sizes, LRU lists) and NUMA allocation rates
-- Source: /proc/zoneinfo
-- Settings
local zoneinfo_path = lunasense.setting("zoneinfo_path", "/proc/zoneinfo")
-- Zones without any present page (Movable, Device when unused) are skipped
local skip_empty_zones = lunasense.setting("skip_empty_zones", true)

-- Fields published by node_exporter: true for a gauge (pages), "rate" for a counter.
-- Depending on the kernel they appear in the per-node stats or in each zone.
local fields = {
	free = true, min = true, low = true, high = true, scanned = true,
	spanned = true, present = true, managed = true,
	nr_active_anon = true, nr_inactive_anon = true, nr_isolated_anon = true, nr_anon_pages = true,
	nr_anon_transparent_hugepages = true, nr_active_file = true, nr_inactive_file = true,
	nr_isolated_file = true, nr_file_pages = true, nr_slab_reclaimable = true,
	nr_slab_unreclaimable = true, nr_mlock_stack = true, nr_kernel_stack = true, nr_mapped = true,
	nr_dirty = true, nr_writeback = true, nr_unevictable = true, nr_shmem = true,
	nr_dirtied = "rate", nr_written = "rate",
	numa_hit = "rate", numa_miss = "rate", numa_foreign = "rate", numa_interleave = "rate",
	numa_local = "rate", numa_other = "rate",
}

-- Parsed first, published after: empty zones are known only after their "present" line.
local sections = {}
local current
local in_pagesets = false
for line in lunasense.lines(zoneinfo_path) do
	local node, zone = line:match("^Node%s+(%d+),%s+zone%s+(%S+)")
	if node then
		current = { node = node, zone = zone, values = {}, order = {} }
		sections[#sections + 1] = current
		in_pagesets = false
	elseif line:find("^%s+per%-node stats") and current then
		-- Statistics of the whole node, before the fields of its first zone
		current = { node = current.node, values = {}, order = {}, zone_section = current }
		sections[#sections + 1] = current
	elseif line:find("^%s+pages free") and current then
		-- Back to the zone after the per-node stats
		current = current.zone_section or current
		local value = line:match("(%d+)$")
		current.values.free = tonumber(value)
		current.order[#current.order + 1] = "free"
	elseif line:find("^%s+pagesets") then
		-- Per CPU page sets: not published
		in_pagesets = true
	elseif current and not in_pagesets then
		local key, value = line:match("^%s+([%w_]+)%s+(%d+)$")
		if key and fields[key] and current.values[key] == nil then
			current.values[key] = tonumber(value)
			current.order[#current.order + 1] = key
		end
	end
end
if current == nil and lunasense.read(zoneinfo_path) then
	error("unexpected format of " .. zoneinfo_path)
end

for _, section in ipairs(sections) do
	local empty = section.zone and skip_empty_zones and section.values.present == 0
	if not empty then
		local where = section.zone and (section.zone .. " ") or ""
		for _, key in ipairs(section.order) do
			local id = lunasense.id("zoneinfo", "node" .. section.node, section.zone or "node", key)
			local value = section.values[key]
			local entry = {
				id = id,
				name = "Zone node " .. section.node .. " " .. where .. key:gsub("_", " "),
			}
			if fields[key] == "rate" then
				entry.value = lunasense.round(lunasense.rate(id, value), 1)
				entry.unit = "/s"
			else
				entry.value = value
			end
			lunasense.add(entry)
		end
	end
end
