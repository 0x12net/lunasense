-- stat: context switch, fork, interrupt and softirq rates, running and blocked processes, boot time
-- Source: /proc/stat
-- Settings
local stat_path = lunasense.setting("stat_path", "/proc/stat")

-- Counters published as rates: field of /proc/stat, id, name.
local rates = {
	ctxt = { "context_switches", "Context switches" },
	processes = { "forks", "Forks" },
	intr = { "interrupts", "Interrupts" },
	softirq = { "softirqs", "Softirqs" },
}
-- Gauges.
local gauges = {
	procs_running = { "procs_running", "Processes running" },
	procs_blocked = { "procs_blocked", "Processes blocked" },
}

for line in lunasense.lines(stat_path) do
	-- intr and softirq are followed by per source counts: only the total is used
	local field, value = line:match("^(%S+)%s+(%d+)")
	if rates[field] then
		local id = lunasense.id("stat", rates[field][1])
		lunasense.add{
			id = id,
			name = rates[field][2],
			value = lunasense.round(lunasense.rate(id, tonumber(value)), 1),
			unit = "/s",
		}
	elseif gauges[field] then
		lunasense.add{
			id = lunasense.id("stat", gauges[field][1]),
			name = gauges[field][2],
			value = tonumber(value),
		}
	elseif field == "btime" then
		-- Seconds since the epoch, as an ISO 8601 timestamp for Home Assistant
		lunasense.add{
			id = "stat_boot_time",
			name = "Boot time",
			value = os.date("!%Y-%m-%dT%H:%M:%S+00:00", tonumber(value)),
			class = "timestamp",
		}
	end
end
