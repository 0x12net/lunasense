-- schedstat: scheduler time running and waiting for a CPU in %, and timeslices per second, over all CPUs
-- Source: /proc/schedstat
-- Settings
local schedstat_path = lunasense.setting("schedstat_path", "/proc/schedstat")

-- "cpuN" lines: fields 7 to 9 are the time running and waiting on the run queue (ns) and the timeslices.
-- Summed over the CPUs: node_exporter publishes them per CPU, the cpu script already gives the per core load.
local running, waiting, timeslices, cpus = 0, 0, 0, 0
for line in lunasense.lines(schedstat_path) do
	if line:find("^cpu%d+ ") then
		local fields = {}
		for number in line:gmatch("%s(%d+)") do
			fields[#fields + 1] = tonumber(number)
		end
		if #fields < 9 then
			error("unexpected line in " .. schedstat_path .. ": " .. line)
		end
		running = running + fields[7]
		waiting = waiting + fields[8]
		timeslices = timeslices + fields[9]
		cpus = cpus + 1
	end
end

if cpus > 0 then
	-- ns per second -> % of the time of one CPU, averaged over the CPUs
	local function percent(key, counter)
		local rate = lunasense.rate(key, counter)
		return rate and lunasense.round(rate / 1e7 / cpus, 1)
	end
	lunasense.add{
		id = "schedstat_running",
		name = "Scheduler running",
		value = percent("running", running),
		unit = "%",
	}
	-- Can exceed 100 % when several tasks wait for the same CPU
	lunasense.add{
		id = "schedstat_waiting",
		name = "Scheduler waiting",
		value = percent("waiting", waiting),
		unit = "%",
	}
	lunasense.add{
		id = "schedstat_timeslices",
		name = "Scheduler timeslices",
		value = lunasense.round(lunasense.rate("timeslices", timeslices), 1),
		unit = "/s",
	}
end
