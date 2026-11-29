-- cgroups: number of control groups and enabled state of each cgroup controller
-- Source: /proc/cgroups

-- Settings
local cgroups_file = lunasense.setting("cgroups_file", "/proc/cgroups")

-- #subsys_name	hierarchy	num_cgroups	enabled
for line in lunasense.lines(cgroups_file) do
	if not line:match("^#") and line:match("%S") then
		local name, _, count, enabled = line:match("^(%S+)%s+(%d+)%s+(%d+)%s+(%d+)%s*$")
		if not name then
			error("unexpected line in " .. cgroups_file .. ": " .. line)
		end
		lunasense.add{
			id = lunasense.id("cgroups", name, "cgroups"),
			name = "Cgroup controller " .. name .. " cgroups",
			value = tonumber(count),
		}
		lunasense.add{
			id = lunasense.id("cgroups", name, "enabled"),
			name = "Cgroup controller " .. name .. " enabled",
			value = enabled == "1",
		}
	end
end
