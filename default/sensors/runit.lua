-- runit: state of the runit services and time since their last change
-- Source: `sv status <service directory>/*`

-- Settings
local service_dir = "/etc/service"
local sv = "sv"
local max_values = 1000

-- node_exporter reads the binary supervise/status files; sv decodes them for us. They are
-- often readable only by root ("unable to open supervise/ok"): such services give no values.
local services = {}
for _, name in ipairs(lunasense.list(service_dir)) do
	if name:match("^[%w%._@+-]+$") and not name:match("^%.") then
		services[#services + 1] = name
	end
end

if #services > 0 then
	local paths = {}
	for index, name in ipairs(services) do
		paths[index] = "'" .. service_dir .. "/" .. name .. "'"
	end
	-- sv exits with the number of services it could not query: ignore its exit code.
	local output = lunasense.run(sv .. " status " .. table.concat(paths, " ") .. " 2>/dev/null || true") or ""
	for line in output:gmatch("[^\n]+") do
		-- "run: /etc/service/sshd: (pid 123) 4567s; run: log: (pid 122) 4567s"
		-- "down: /etc/service/foo: 12s, normally up"
		local state, path, rest = line:match("^(%a+): ([^:]+): ([^;]*)")
		local name = path and path:match("([^/]+)$")
		if name and (state == "run" or state == "down" or state == "finish") and #sensor.values < max_values - 1 then
			local label = "Runit " .. name .. " "
			lunasense.add{ id = lunasense.id("runit", name, "state"), name = label .. "state", value = state }
			lunasense.add{
				id = lunasense.id("runit", name, "duration"),
				name = label .. "time in state",
				value = tonumber(rest:match("(%d+)s") or ""),
				unit = "s",
				class = "duration",
			}
		end
	end
end
