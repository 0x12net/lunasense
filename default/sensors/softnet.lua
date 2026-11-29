-- softnet: network packets processed, dropped and squeezed per second in the softirq backlog, summed over the CPUs
-- Source: /proc/net/softnet_stat
-- Settings
local softnet_path = lunasense.setting("softnet_path", "/proc/net/softnet_stat")

-- Columns (1-based) of the hexadecimal counters, one line per CPU
local counters = {
	{ 1, "processed", "processed" },
	{ 2, "dropped", "dropped" },
	{ 3, "times_squeezed", "times squeezed" },
	{ 9, "cpu_collision", "CPU collisions" },
	{ 10, "received_rps", "received RPS" },
	{ 11, "flow_limit_count", "flow limit" },
}
-- Column of the backlog length (a gauge), on kernels >= 5.10
local backlog_column = 12

local sums = {}
local backlog
local cpus = 0
for line in lunasense.lines(softnet_path) do
	local values = {}
	for word in line:gmatch("%S+") do
		local value = tonumber(word, 16)
		if value == nil then
			error("unexpected line in " .. softnet_path .. ": " .. line)
		end
		values[#values + 1] = value
	end
	if #values < 3 then
		error("unexpected line in " .. softnet_path .. ": " .. line)
	end
	cpus = cpus + 1
	for _, counter in ipairs(counters) do
		local value = values[counter[1]]
		if value then
			sums[counter[2]] = (sums[counter[2]] or 0) + value
		end
	end
	if #values >= 13 then
		backlog = (backlog or 0) + values[backlog_column]
	end
end

if cpus > 0 then
	for _, counter in ipairs(counters) do
		local key = counter[2]
		if sums[key] then
			lunasense.add({
				id = lunasense.id("softnet", key),
				name = "Softnet " .. counter[3],
				value = lunasense.round(lunasense.rate(key, sums[key]), 2),
				unit = "/s",
			})
		end
	end
	if backlog then
		lunasense.add({ id = "softnet_backlog_length", name = "Softnet backlog length", value = backlog })
	end
end
