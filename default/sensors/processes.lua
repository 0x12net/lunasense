-- processes: number of processes and threads, per state, and their limits
-- Source: /proc/<pid>/stat, /proc/<pid>/task/<tid>/stat, /proc/sys/kernel/{pid_max,threads-max}
-- Settings
local proc_dir = lunasense.setting("proc_dir", "/proc")
-- Reading every thread is what node_exporter does; false counts the threads without their states (cheaper)
local thread_states = lunasense.setting("thread_states", true)
-- Thread states only up to this many threads: reading every thread takes seconds on very large systems
local max_thread_states = lunasense.setting("max_thread_states", 10000)

local state_names = {
	R = "running", S = "sleeping", D = "disk_sleep", Z = "zombie", T = "stopped",
	t = "tracing_stop", X = "dead", x = "dead", K = "wakekill", W = "waking", P = "parked", I = "idle",
}
-- Always published, so that Home Assistant keeps seeing them at 0
local main_states = { "running", "sleeping", "disk_sleep", "zombie", "stopped", "idle" }

-- State and number of threads from a stat file. The command (2nd field) is in parentheses and
-- may contain spaces and parentheses: the fields start after the last ')'.
local function parse_stat(path)
	local content = lunasense.read(path)
	if not content then
		return nil -- the process exited meanwhile
	end
	local after = content:match(".*%)%s+(.*)$")
	if not after then
		error("unexpected format of " .. path)
	end
	local fields = {}
	for field in after:gmatch("%S+") do
		fields[#fields + 1] = field
	end
	-- after the command: state is field 3 of the file, num_threads field 20
	return fields[1], tonumber(fields[18])
end

local pids, threads = 0, 0
local states, tstates = {}, {}
local seen_pids = {}
for _, name in ipairs(lunasense.list(proc_dir)) do
	if name:find("^%d+$") then
		local state, count = parse_stat(proc_dir .. "/" .. name .. "/stat")
		if state then
			pids = pids + 1
			seen_pids[#seen_pids + 1] = name
			threads = threads + (count or 0)
			local key = state_names[state] or "other"
			states[key] = (states[key] or 0) + 1
		end
	end
end

-- Thread states: one stat file per thread, only when the thread count (from num_threads) is moderate
thread_states = thread_states and threads <= max_thread_states
if thread_states then
	for _, name in ipairs(seen_pids) do
		local task_dir = proc_dir .. "/" .. name .. "/task"
		for _, tid in ipairs(lunasense.list(task_dir)) do
			local tstate = parse_stat(task_dir .. "/" .. tid .. "/stat")
			if tstate then
				local tkey = state_names[tstate] or "other"
				tstates[tkey] = (tstates[tkey] or 0) + 1
			end
		end
	end
end

if pids > 0 then
	lunasense.add{ id = "processes_pids", name = "Processes", value = pids }
	lunasense.add{ id = "processes_threads", name = "Threads", value = threads }
	-- Main states first, then the rare ones present
	local function publish(prefix, label, counts)
		local seen = {}
		for _, state in ipairs(main_states) do
			seen[state] = true
			lunasense.add{
				id = lunasense.id("processes", prefix, state),
				name = label .. " " .. state:gsub("_", " "),
				value = counts[state] or 0,
			}
		end
		local others = {}
		for state in pairs(counts) do
			if not seen[state] then
				others[#others + 1] = state
			end
		end
		table.sort(others)
		for _, state in ipairs(others) do
			lunasense.add{
				id = lunasense.id("processes", prefix, state),
				name = label .. " " .. state:gsub("_", " "),
				value = counts[state],
			}
		end
	end
	publish("state", "Processes", states)
	if thread_states then
		publish("threads_state", "Threads", tstates)
	end
end

local pid_max = lunasense.number(proc_dir .. "/sys/kernel/pid_max")
if pid_max then
	lunasense.add{ id = "processes_max_processes", name = "Processes maximum", value = pid_max }
end
local threads_max = lunasense.number(proc_dir .. "/sys/kernel/threads-max")
if threads_max then
	lunasense.add{ id = "processes_max_threads", name = "Threads maximum", value = threads_max }
end
