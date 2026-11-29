-- rapl: power drawn by the RAPL zones (CPU packages, cores, uncore, DRAM, platform)
-- Source: /sys/class/powercap/intel-rapl*:*/{name,energy_uj}

-- Settings
local powercap_dir = lunasense.setting("powercap_dir", "/sys/class/powercap")

-- energy_uj is readable only by root on recent kernels (CVE-2020-8694): no values then.
-- A counter wrapping at max_energy_range_uj gives no value for one run.
local zones = {}
for _, entry in ipairs(lunasense.list(powercap_dir)) do
	-- "intel-rapl:0" (package 0), "intel-rapl:0:1" (sub-zone 1 of package 0), "intel-rapl-mmio:0"
	local kind, index = entry:match("^([%w-]+):([%d:]+)$")
	if kind then
		local dir = powercap_dir .. "/" .. entry
		zones[entry] = { kind = kind, index = index, dir = dir, name = lunasense.read(dir .. "/name") }
	end
end

local names = {}
for entry in pairs(zones) do
	names[#names + 1] = entry
end
table.sort(names)

for _, entry in ipairs(names) do
	local zone = zones[entry]
	local energy = lunasense.number(zone.dir .. "/energy_uj")
	if zone.name and energy then
		-- Sub-zones are named after their package: "package-0 core", ids "rapl_package_0_core".
		local label = zone.name
		local parent = zones[entry:match("^(.+):%d+$") or ""]
		if parent and parent.name then
			label = parent.name .. " " .. label
		end
		if zone.kind ~= "intel-rapl" then
			label = zone.kind:gsub("^intel%-rapl%-", "") .. " " .. label
		end
		local power = lunasense.rate(entry, energy)
		lunasense.add{
			id = lunasense.id("rapl", (label:gsub("[%s-]", "_"))),
			name = "RAPL " .. label .. " power",
			value = power and lunasense.round(power / 1e6, 2),
			unit = "W",
			class = "power",
		}
	end
end
