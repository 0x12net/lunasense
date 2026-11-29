-- supervisord: state and uptime of the processes managed by supervisord
-- Source: `supervisorctl status`

-- Settings
local supervisorctl = lunasense.setting("supervisorctl", "supervisorctl")
-- Options for supervisorctl, e.g. "-c /etc/supervisor/supervisord.conf" or "-s http://localhost:9001"
local options = lunasense.setting("options", "")
local max_values = lunasense.setting("max_values", 1000)

-- node_exporter calls the XML-RPC interface (http://localhost:9001/RPC2); Lua has no HTTP
-- client: supervisorctl gives the same data, when its socket is readable by this user.
local states = { STOPPED = true, STARTING = true, RUNNING = true, BACKOFF = true, STOPPING = true, EXITED = true, FATAL = true, UNKNOWN = true }

-- supervisorctl exits with 3 when a process is not running: ignore its exit code.
local output = lunasense.run(supervisorctl .. " " .. options .. " status 2>/dev/null || true") or ""
for line in output:gmatch("[^\n]+") do
	-- "group:name   RUNNING   pid 1234, uptime 1 day, 2:03:04"
	local name, state, description = line:match("^(%S+)%s+(%u+)%s*(.*)$")
	if name and states[state] and #sensor.values < max_values - 1 then
		local label = "Supervisord " .. name .. " "
		lunasense.add{ id = lunasense.id("supervisord", name, "state"), name = label .. "state", value = state:lower() }
		local uptime
		if state == "RUNNING" then
			local days = tonumber(description:match("uptime (%d+) days?,") or "0")
			local hours, minutes, seconds = description:match("(%d+):(%d%d):(%d%d)%s*$")
			if hours then
				uptime = ((days * 24 + tonumber(hours)) * 60 + tonumber(minutes)) * 60 + tonumber(seconds)
			end
		end
		-- 0 when the process is not running
		lunasense.add{
			id = lunasense.id("supervisord", name, "uptime"),
			name = label .. "uptime",
			value = uptime or (state ~= "RUNNING" and 0 or nil),
			unit = "s",
			class = "duration",
		}
	end
end
