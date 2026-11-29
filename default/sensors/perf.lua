-- perf: system wide rates of CPU hardware and software events (cycles, instructions, cache misses, faults...)
-- Source: `perf stat -a -x, -e <events> -- sleep <window>`

-- Settings
local perf = lunasense.setting("perf", "perf")
-- Measured window in seconds, each run: the script lasts that long.
local window = lunasense.setting("window", 0.2)
-- perf event, id, name. node_exporter's cache profilers (L1, LLC, TLB...) are left out.
local events = lunasense.setting("events", {
	{ "cycles", "cpu_cycles", "CPU cycles" },
	{ "instructions", "instructions", "instructions" },
	{ "branch-instructions", "branch_instructions", "branch instructions" },
	{ "branch-misses", "branch_misses", "branch misses" },
	{ "cache-references", "cache_references", "cache references" },
	{ "cache-misses", "cache_misses", "cache misses" },
	{ "ref-cycles", "ref_cpu_cycles", "reference CPU cycles" },
	{ "stalled-cycles-frontend", "stalled_cycles_frontend", "stalled cycles frontend" },
	{ "stalled-cycles-backend", "stalled_cycles_backend", "stalled cycles backend" },
	{ "page-faults", "page_faults", "page faults" },
	{ "context-switches", "context_switches", "context switches" },
	{ "cpu-migrations", "cpu_migrations", "CPU migrations" },
	{ "minor-faults", "minor_faults", "minor faults" },
	{ "major-faults", "major_faults", "major faults" },
})

-- node_exporter opens the counters with the perf_event_open syscall, impossible from Lua: the perf
-- tool counts them over a short window instead. System wide counting needs
-- kernel.perf_event_paranoid <= 0 (or CAP_PERFMON): perf fails otherwise, and there are no values.
-- Counts are summed over the CPUs (node_exporter publishes them per CPU).
local names = {}
for index, event in ipairs(events) do
	names[index] = event[1]
end
local output = lunasense.run(string.format("%s stat -a -x, -o /dev/stdout -e %s -- sleep %g", perf, table.concat(names, ","), window))
if output then
	local counts = {}
	for line in output:gmatch("[^\n]+") do
		-- "123456,,cycles,200123456,100.00,,", "<not supported>,,ref-cycles,0,100.00,,"
		local value, event = line:match("^([^,]*),[^,]*,([^,]+)")
		value = value and tonumber(value)
		if value then
			-- Hybrid CPUs count per core type: "cpu_core/cycles/", "cpu_atom/cycles/"; ":u" modifiers
			event = event:gsub("^[%w_]+/(.-)/$", "%1"):gsub(":%a+$", "")
			counts[event] = (counts[event] or 0) + value
		end
	end
	for _, event in ipairs(events) do
		local count = counts[event[1]]
		if count then
			lunasense.add{
				id = lunasense.id("perf", event[2]),
				name = "Perf " .. event[3],
				value = lunasense.round(count / window),
				unit = "/s",
			}
		end
	end
	if counts.cycles and counts.instructions and counts.cycles > 0 then
		lunasense.add{
			id = "perf_instructions_per_cycle",
			name = "Perf instructions per cycle",
			value = lunasense.round(counts.instructions / counts.cycles, 2),
		}
	end
end
