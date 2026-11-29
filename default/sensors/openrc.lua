-- openrc: number of OpenRC services per state, failed services, current runlevel, system state and OpenRC version
-- Source: `rc-status --all --format ini`, `rc-status --runlevel`, `rc-status --version`
-- Settings
local rc_status = lunasense.setting("rc_status", "rc-status")
-- Runlevels whose services are not counted: those of the shutdown runlevel are stopped
-- while the system runs.
local ignored_runlevels = lunasense.setting("ignored_runlevels", { "shutdown" })
-- Services published one by one (their state, e.g. "started"), none by default.
local watched_services = lunasense.setting("watched_services", {
	-- "sshd",
	-- "docker",
})

-- No node_exporter collector: the counterpart of the systemd sensor for Alpine, Gentoo,
-- Artix... "[<runlevel>]" or "[Dynamic hotplugged]" sections, then "<service> = <state>"
-- lines, the state followed by the uptime for started services: " started 01:23:45 (0)".
local output = lunasense.run(rc_status .. " --all --format ini")
if output then
	local ignored = {}
	for _, runlevel in ipairs(ignored_runlevels) do
		ignored[runlevel] = true
	end

	local states = { "started", "stopped", "starting", "stopping", "inactive", "scheduled", "crashed", "failed" }
	local counts = {}
	for _, state in ipairs(states) do
		counts[state] = 0
	end
	local services = {}
	local failed = {}
	local section
	for line in output:gmatch("[^\n]+") do
		local name = line:match("^%[(.*)%]%s*$")
		if name then
			section = name
		else
			local service, state = line:match("^%s*(%S+)%s*=%s*(%S+)")
			-- A service is listed in each runlevel it belongs to: counted once.
			if service and not ignored[section] and not services[service] then
				services[service] = state
				if not counts[state] then
					-- "unsupervised" and the states of newer versions
					counts[state] = 0
					states[#states + 1] = state
				end
				counts[state] = counts[state] + 1
				if state == "crashed" or state == "failed" then
					failed[#failed + 1] = service
				end
			end
		end
	end

	if next(services) then
		for _, state in ipairs(states) do
			lunasense.add{
				id = lunasense.id("openrc", "services", state),
				name = "OpenRC services " .. state,
				value = counts[state],
			}
		end
		-- Home Assistant states are at most 255 characters long.
		table.sort(failed)
		local failed_text = #failed > 0 and table.concat(failed, ", ") or "none"
		if #failed_text > 255 then
			failed_text = failed_text:sub(1, 251) .. " ..."
		end
		lunasense.add{ id = "openrc_failed_services", name = "OpenRC failed services", value = failed_text }
		for _, service in ipairs(watched_services) do
			lunasense.add{
				id = lunasense.id("openrc", "service", service),
				name = "OpenRC service " .. service,
				-- A service in no runlevel and not started is not listed: stopped.
				value = services[service] or "stopped",
			}
		end

		-- Like "systemctl is-system-running": degraded when a service crashed or failed.
		-- Crashed daemons are seen only when their pid files are readable.
		local state = "running"
		if #failed > 0 then
			state = "degraded"
		elseif counts.starting > 0 then
			state = "starting"
		elseif counts.stopping > 0 then
			state = "stopping"
		end
		lunasense.add{ id = "openrc_system_state", name = "OpenRC system state", value = state }

		local runlevel = (lunasense.run(rc_status .. " --runlevel") or ""):match("%S+")
		if runlevel then
			lunasense.add{ id = "openrc_runlevel", name = "OpenRC runlevel", value = runlevel }
		end

		-- Static: run once, kept between runs. "rc-status (OpenRC) 0.54"
		if openrc_version == nil then
			openrc_version = (lunasense.run(rc_status .. " --version") or ""):match("%(OpenRC%)%s+(%S+)") or false
		end
		if openrc_version then
			lunasense.add{ id = "openrc_version", name = "OpenRC version", value = openrc_version }
		end
	end
end
