-- sysctl: values of chosen kernel parameters (sysctl), none by default
-- Source: /proc/sys/*

-- Settings
-- Names like `sysctl` takes them. A parameter with several numbers is published once per
-- number ("_0", "_1"...), or with the field names given after ':', like node_exporter's
-- --collector.sysctl.include. Values that are not numbers are published as text.
local sysctls = lunasense.setting("sysctls", {
	-- "vm.swappiness",
	-- "fs.file-nr:allocated,unused,max",
	-- "net.ipv4.ip_local_port_range:low,high",
	-- "kernel.random.boot_id",
})
local proc_sys_dir = lunasense.setting("proc_sys_dir", "/proc/sys")

for _, include in ipairs(sysctls) do
	local name, keys = include:match("^([^:]+):?(.*)$")
	-- Dots separate the levels; slashes may be used too (net/ipv4/conf/eth0.1/forwarding).
	local path = name:find("/", 1, true) and name or name:gsub("%.", "/")
	local content = lunasense.read(proc_sys_dir .. "/" .. path)
	if content then
		local fields = {}
		for field in content:gmatch("%S+") do
			fields[#fields + 1] = field
		end
		local names = {}
		for key in keys:gmatch("[^,]+") do
			names[#names + 1] = key
		end
		local numeric = #fields > 0
		for _, field in ipairs(fields) do
			numeric = numeric and tonumber(field) ~= nil
		end
		if not numeric or #fields == 1 then
			lunasense.add{
				id = lunasense.id("sysctl", name),
				name = "Sysctl " .. name,
				value = numeric and tonumber(fields[1]) or content,
			}
		else
			if #names > 0 and #names ~= #fields then
				error("sysctl " .. name .. " has " .. #fields .. " values but " .. #names .. " names are given")
			end
			for index, field in ipairs(fields) do
				local key = names[index] or tostring(index - 1)
				lunasense.add{
					id = lunasense.id("sysctl", name, key),
					name = "Sysctl " .. name .. " " .. key,
					value = tonumber(field),
				}
			end
		end
	end
end
