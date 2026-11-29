-- vmstat: virtual memory event rates (page faults, paging, swapping, OOM kills)
-- Source: /proc/vmstat
-- Settings
local vmstat_path = lunasense.setting("vmstat_path", "/proc/vmstat")
-- Lua patterns of the fields, node_exporter default --collector.vmstat.fields:
-- ^(oom_kill|pgpg|pswp|pg.*fault).*
local fields = lunasense.setting("fields", { "^oom_kill", "^pgpg", "^pswp", "^pg.*fault" })

local function selected(field)
	for _, pattern in ipairs(fields) do
		if field:find(pattern) then
			return true
		end
	end
	return false
end

for line in lunasense.lines(vmstat_path) do
	local field, value = line:match("^(%S+)%s+(%d+)$")
	if not field then
		error("unexpected line in " .. vmstat_path .. ": " .. line)
	end
	if selected(field) then
		local rate = lunasense.rate(field, tonumber(value))
		if field:find("^pgpg") then
			-- pgpgin and pgpgout count KiB, not pages
			lunasense.add{
				id = lunasense.id("vmstat", field),
				name = "VM " .. field,
				value = rate and lunasense.round(rate * 1024),
				unit = "B/s",
				class = "data_rate",
			}
		else
			lunasense.add{
				id = lunasense.id("vmstat", field),
				name = "VM " .. field,
				value = lunasense.round(rate, 1),
				unit = "/s",
			}
		end
	end
end
