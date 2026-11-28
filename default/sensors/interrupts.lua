-- interrupts: hardware interrupts per second per IRQ, summed over the CPUs
-- Source: /proc/interrupts
-- Settings
local interrupts_path = "/proc/interrupts"
-- Safety limit below the 1000 values of a script (machines with many MSI vectors)
local max_irqs = 900

local cpus
for line in lunasense.lines(interrupts_path) do
	if not cpus then
		-- Header "CPU0 CPU1 ...": number of count columns
		cpus = 0
		for _ in line:gmatch("CPU%d+") do
			cpus = cpus + 1
		end
		if cpus == 0 then
			error("unexpected header in " .. interrupts_path .. ": " .. line)
		end
	elseif #sensor.values < max_irqs then
		local irq, rest = line:match("^%s*([%w_]+):(.*)$")
		if not irq then
			error("unexpected line in " .. interrupts_path .. ": " .. line)
		end
		-- Up to `cpus` counts, then the chip, type and devices ("IO-APIC 1-edge i8042").
		-- ERR and MIS have a single count.
		local total, columns = 0, 0
		local position = 1
		while columns < cpus do
			local start, finish, count = rest:find("^%s+(%d+)", position)
			if not start then
				break
			end
			total = total + tonumber(count)
			columns = columns + 1
			position = finish + 1
		end
		local info = rest:sub(position):gsub("^%s+", ""):gsub("%s+", " ")
		local name = "Interrupts " .. irq
		if irq:find("^%d+$") then
			-- Numbered IRQ: devices are the last field
			local devices = info:match("%S+%s+%S+%s+(.+)$")
			if devices then
				name = name .. " " .. devices
			end
		elseif info ~= "" then
			name = name .. " " .. info
		end
		local id = lunasense.id("interrupts", irq)
		lunasense.add{
			id = id,
			name = name,
			value = lunasense.round(lunasense.rate(id, total), 1),
			unit = "/s",
		}
	end
end
