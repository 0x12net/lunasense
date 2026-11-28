-- vmstat: virtual memory event rates (page faults, paging, swapping, OOM kills)
-- Source: /proc/vmstat
-- Settings
local vmstat_path = "/proc/vmstat"
-- node_exporter default --collector.vmstat.fields: ^(oom_kill|pgpg|pswp|pg.*fault).*
local function selected(field)
	return field:find("^oom_kill") or field:find("^pgpg") or field:find("^pswp") or field:find("^pg.*fault")
end

for line in lunasense.lines(vmstat_path) do
	local field, value = line:match("^(%S+)%s+(%d+)$")
	if not field then
		error("unexpected line in " .. vmstat_path .. ": " .. line)
	end
	if selected(field) then
		lunasense.add{
			id = lunasense.id("vmstat", field),
			name = "VM " .. field,
			value = lunasense.round(lunasense.rate(field, tonumber(value)), 1),
			unit = "/s",
		}
	end
end
