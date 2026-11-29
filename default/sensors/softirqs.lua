-- softirqs: software interrupts per second per type, summed over the CPUs
-- Source: /proc/softirqs
-- Settings
local softirqs_path = lunasense.setting("softirqs_path", "/proc/softirqs")

local header = true
for line in lunasense.lines(softirqs_path) do
	if header then
		-- "CPU0 CPU1 ..."
		if not line:find("^%s*CPU%d") then
			error("unexpected header in " .. softirqs_path .. ": " .. line)
		end
		header = false
	else
		local kind, counts = line:match("^%s*([%w_]+):(.*)$")
		if not kind then
			error("unexpected line in " .. softirqs_path .. ": " .. line)
		end
		local total = 0
		for count in counts:gmatch("%d+") do
			total = total + tonumber(count)
		end
		local id = lunasense.id("softirqs", kind)
		lunasense.add{
			id = id,
			name = "Softirqs " .. kind,
			value = lunasense.round(lunasense.rate(id, total), 1),
			unit = "/s",
		}
	end
end
