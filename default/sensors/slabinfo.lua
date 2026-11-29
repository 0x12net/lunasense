-- slabinfo: objects and object size of the largest kernel slab caches (readable by root only)
-- Source: /proc/slabinfo
-- Settings
local slabinfo_path = lunasense.setting("slabinfo_path", "/proc/slabinfo")
-- node_exporter --collector.slabinfo.slabs-include / slabs-exclude defaults: every slab.
-- Lua patterns matched against the slab name; an empty exclude list excludes nothing.
local include = lunasense.setting("slab_include", { ".*" })
local exclude = lunasense.setting("slab_exclude", {})
-- Only the largest caches (objects x object size), 3 values each, to stay far from 1000 values
local max_slabs = lunasense.setting("max_slabs", 100)

local function matches(name, patterns)
	for _, pattern in ipairs(patterns) do
		if name:find("^" .. pattern .. "$") then
			return true
		end
	end
	return false
end

-- Unreadable as an unprivileged user: no values
local slabs = {}
local first = true
for line in lunasense.lines(slabinfo_path) do
	if first then
		if not line:find("^slabinfo %- version: 2") then
			error("unexpected header in " .. slabinfo_path .. ": " .. line)
		end
		first = false
	elseif not line:find("^#") then
		-- name active_objs num_objs objsize objperslab pagesperslab : tunables ... : slabdata ...
		local name, active, objects, size = line:match("^(%S+)%s+(%d+)%s+(%d+)%s+(%d+)%s+%d+%s+%d+")
		if not name then
			error("unexpected line in " .. slabinfo_path .. ": " .. line)
		end
		if matches(name, include) and not matches(name, exclude) then
			active, objects, size = tonumber(active), tonumber(objects), tonumber(size)
			slabs[#slabs + 1] = { name = name, active = active, objects = objects, size = size, total = objects * size }
		end
	end
end

table.sort(slabs, function(a, b)
	if a.total ~= b.total then
		return a.total > b.total
	end
	return a.name < b.name
end)
for index = 1, math.min(#slabs, max_slabs) do
	local slab = slabs[index]
	lunasense.add{
		id = lunasense.id("slabinfo", slab.name, "active_objects"),
		name = "Slab " .. slab.name .. " active objects",
		value = slab.active,
	}
	lunasense.add{
		id = lunasense.id("slabinfo", slab.name, "objects"),
		name = "Slab " .. slab.name .. " objects",
		value = slab.objects,
	}
	lunasense.add{
		id = lunasense.id("slabinfo", slab.name, "object_size"),
		name = "Slab " .. slab.name .. " object size",
		value = slab.size,
		unit = "B",
		class = "data_size",
	}
end
