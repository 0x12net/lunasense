-- cpufreq: current CPU frequency per core, frequency limits and governor
-- Source: /sys/devices/system/cpu/cpu*/cpufreq
-- Settings
local cpu_dir = "/sys/devices/system/cpu"

-- Frequency in MHz from a file in kHz, nil if absent.
local function mhz(path)
	local khz = lunasense.number(path)
	return khz and lunasense.round(khz / 1000)
end

local first
for _, name in ipairs(lunasense.list(cpu_dir)) do
	local cpu = name:match("^cpu(%d+)$")
	local dir = cpu_dir .. "/" .. name .. "/cpufreq"
	if cpu then
		-- scaling_cur_freq is readable by everybody, cpuinfo_cur_freq only by root
		local current = mhz(dir .. "/scaling_cur_freq") or mhz(dir .. "/cpuinfo_cur_freq")
		if current then
			first = first or dir
			lunasense.add{
				id = lunasense.id("cpufreq", "core" .. cpu, "frequency"),
				name = "CPU core " .. cpu .. " frequency",
				value = current,
				unit = "MHz",
				class = "frequency",
			}
		end
	end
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
