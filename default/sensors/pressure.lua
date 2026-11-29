-- pressure: pressure stall information, share of time tasks are stalled on CPU, IO, memory and IRQ in %
-- Source: /proc/pressure/{cpu,io,memory,irq}
-- Settings
local pressure_dir = lunasense.setting("pressure_dir", "/proc/pressure")
local resources = lunasense.setting("resources", { "cpu", "io", "memory", "irq" })

-- "some": at least one task stalled ("waiting" in node_exporter), "full": all non idle tasks stalled ("stalled").
local kinds = { some = "waiting", full = "stalled" }

for _, resource in ipairs(resources) do
	local path = pressure_dir .. "/" .. resource
	for line in lunasense.lines(path) do
		local kind, total = line:match("^(%a+) .*total=(%d+)")
		if not kind or not kinds[kind] then
			error("unexpected line in " .. path .. ": " .. line)
		end
		local id = lunasense.id("pressure", resource, kinds[kind])
		-- total is in microseconds
		local rate = lunasense.rate(id, tonumber(total))
		lunasense.add{
			id = id,
			name = "Pressure " .. resource .. " " .. kinds[kind],
			value = rate and lunasense.round(rate / 1e4, 2),
			unit = "%",
		}
	end
end
