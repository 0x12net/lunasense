-- cpu_vulnerabilities: state of the mitigation of each known CPU vulnerability
-- Source: /sys/devices/system/cpu/vulnerabilities/*
-- Settings
local vulnerabilities_dir = lunasense.setting("vulnerabilities_dir", "/sys/devices/system/cpu/vulnerabilities")

sensor.period = 3600

-- "Not affected", "Vulnerable...", "Mitigation: ...". Home Assistant states are limited to 255 characters.
for _, codename in ipairs(lunasense.list(vulnerabilities_dir)) do
	local state = lunasense.read(vulnerabilities_dir .. "/" .. codename)
	if state then
		lunasense.add{
			id = lunasense.id("cpu_vulnerabilities", codename),
			name = "CPU vulnerability " .. codename:gsub("_", " "),
			value = (state:sub(1, 255)),
		}
	end
end
