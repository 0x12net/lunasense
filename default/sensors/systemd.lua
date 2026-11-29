-- systemd: number of units per state, failed units, system state, systemd version and virtualization
-- Source: `systemctl list-units --all`, `systemctl is-system-running`, `systemctl --version`, `systemd-detect-virt`

-- Settings
local systemctl = lunasense.setting("systemctl", "systemctl")
local detect_virt = lunasense.setting("detect_virt", "systemd-detect-virt")
-- Units published one by one (active and sub state, e.g. "active (running)"), none by default:
-- node_exporter publishes every unit, too many values for Home Assistant.
local watched_units = lunasense.setting("watched_units", {
	-- "sshd.service",
	-- "docker.service",
})

-- node_exporter talks D-Bus to systemd, impossible from Lua: systemctl gives the same data.
-- The ACTIVE column: active, activating, deactivating, inactive, failed (and reloading, maintenance...).
local output = lunasense.run(systemctl .. " list-units --all --no-legend --plain")
if output then
	local states = { "active", "activating", "deactivating", "inactive", "failed" }
	local counts = { active = 0, activating = 0, deactivating = 0, inactive = 0, failed = 0 }
	local units = {}
	local failed = {}
	for line in output:gmatch("[^\n]+") do
		-- UNIT LOAD ACTIVE SUB DESCRIPTION; "●" marks broken units in some versions
		local unit, active, sub = line:gsub("^%s*●%s*", ""):match("^(%S+)%s+%S+%s+(%S+)%s+(%S+)")
		if unit then
			if not counts[active] then
				counts[active] = 0
				states[#states + 1] = active
			end
			counts[active] = counts[active] + 1
			units[unit] = active .. " (" .. sub .. ")"
			if active == "failed" then
				failed[#failed + 1] = unit
			end
		end
	end
	for _, state in ipairs(states) do
		lunasense.add{ id = lunasense.id("systemd", "units", state), name = "Systemd units " .. state, value = counts[state] }
	end
	-- Home Assistant states are at most 255 characters long.
	local failed_text = #failed > 0 and table.concat(failed, ", ") or "none"
	if #failed_text > 255 then
		failed_text = failed_text:sub(1, 251) .. " ..."
	end
	lunasense.add{ id = "systemd_failed_units", name = "Systemd failed units", value = failed_text }
	for _, unit in ipairs(watched_units) do
		lunasense.add{
			id = lunasense.id("systemd", "unit", unit),
			name = "Systemd unit " .. unit,
			-- A unit that is not loaded is not listed: inactive.
			value = units[unit] or "inactive (dead)",
		}
	end

	-- running, degraded, starting, maintenance, stopping...; exit code 1 when not running.
	local state = (lunasense.run(systemctl .. " is-system-running 2>/dev/null || true") or ""):match("%S+")
	if state then
		lunasense.add{ id = "systemd_system_state", name = "Systemd system state", value = state }
	end

	-- Static: run once, kept between runs.
	if systemd_version == nil then
		systemd_version = (lunasense.run(systemctl .. " --version") or ""):match("^systemd (%S+)") or false
	end
	if systemd_version then
		lunasense.add{ id = "systemd_version", name = "Systemd version", value = systemd_version }
	end
	if systemd_virtualization == nil then
		-- "kvm", "docker"... or "none" (with exit code 1)
		systemd_virtualization = (lunasense.run(detect_virt .. " 2>/dev/null || true") or ""):match("%S+") or false
	end
	if systemd_virtualization then
		lunasense.add{ id = "systemd_virtualization", name = "Virtualization", value = systemd_virtualization }
	end
end
