-- uname: kernel name, release, version, machine architecture, host and domain names
-- Source: /proc/sys/kernel/{ostype,osrelease,version,hostname,domainname}, `uname -m`

-- Settings
local kernel_dir = lunasense.setting("kernel_dir", "/proc/sys/kernel")

sensor.period = 3600

local function add(field, name, value)
	if value and value ~= "" then
		lunasense.add{ id = lunasense.id("uname", field), name = "Uname " .. name, value = value }
	end
end

add("sysname", "system name", lunasense.read(kernel_dir .. "/ostype"))
add("release", "release", lunasense.read(kernel_dir .. "/osrelease"))
add("version", "version", lunasense.read(kernel_dir .. "/version"))
-- The machine architecture has no file: uname(2) only, run once an hour.
add("machine", "machine", ((lunasense.run("uname -m") or ""):gsub("%s+$", "")))
add("nodename", "node name", lunasense.read(kernel_dir .. "/hostname"))
add("domainname", "domain name", lunasense.read(kernel_dir .. "/domainname"))
