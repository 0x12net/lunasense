-- cpufreq: current CPU frequency per core (minimum, average, maximum on many CPUs), frequency limits and governor
-- Source: /sys/devices/system/cpu/cpu*/cpufreq
-- Settings
local cpu_dir = lunasense.setting("cpu_dir", "/sys/devices/system/cpu")
-- Above this number of CPUs: minimum, average and maximum frequency instead of one value per core
local max_cores = lunasense.setting("max_cores", 64)

-- Frequency in MHz from a file in kHz, nil if absent.
local function mhz(path)
	local khz = lunasense.number(path)
	return khz and lunasense.round(khz / 1000)
end

local first
local cores = {}
for _, name in ipairs(lunasense.list(cpu_dir)) do
	local cpu = name:match("^cpu(%d+)$")
	local dir = cpu_dir .. "/" .. name .. "/cpufreq"
	if cpu then
		-- scaling_cur_freq is readable by everybody, cpuinfo_cur_freq only by root
		local current = mhz(dir .. "/scaling_cur_freq") or mhz(dir .. "/cpuinfo_cur_freq")
		if current then
			first = first or dir
			cores[#cores + 1] = { cpu = cpu, frequency = current }
		end
	end
end

local function add_frequency(id, name, value)
	lunasense.add{ id = id, name = name, value = value, unit = "MHz", class = "frequency" }
end

if #cores <= max_cores then
	for _, core in ipairs(cores) do
		add_frequency(lunasense.id("cpufreq", "core" .. core.cpu, "frequency"),
			"CPU core " .. core.cpu .. " frequency", core.frequency)
	end
else
	local minimum, maximum, sum = math.huge, 0, 0
	for _, core in ipairs(cores) do
		minimum = math.min(minimum, core.frequency)
		maximum = math.max(maximum, core.frequency)
		sum = sum + core.frequency
	end
	add_frequency("cpufreq_frequency_min", "CPU frequency minimum", minimum)
	add_frequency("cpufreq_frequency_avg", "CPU frequency average", lunasense.round(sum / #cores))
	add_frequency("cpufreq_frequency_max", "CPU frequency maximum", maximum)
end

-- Limits and governor are almost always the same on every core: those of the first one.
if first then
	local limits = {
		{ "cpuinfo_min_freq", "hardware_min", "hardware minimum" },
		{ "cpuinfo_max_freq", "hardware_max", "hardware maximum" },
		{ "scaling_min_freq", "scaling_min", "scaling minimum" },
		{ "scaling_max_freq", "scaling_max", "scaling maximum" },
	}
	for _, limit in ipairs(limits) do
		local value = mhz(first .. "/" .. limit[1])
		if value then
			lunasense.add{
				id = lunasense.id("cpufreq", limit[2]),
				name = "CPU frequency " .. limit[3],
				value = value,
				unit = "MHz",
				class = "frequency",
			}
		end
	end
	local governor = lunasense.read(first .. "/scaling_governor")
	if governor then
		lunasense.add{ id = "cpufreq_governor", name = "CPU frequency governor", value = governor }
	end
	local driver = lunasense.read(first .. "/scaling_driver")
	if driver then
		lunasense.add{ id = "cpufreq_driver", name = "CPU frequency driver", value = driver }
	end
end
