-- logind: number of login sessions, per type, class and remote or local
-- Source: `loginctl list-sessions`, `loginctl show-session`

-- Settings
local loginctl = lunasense.setting("loginctl", "loginctl")

-- node_exporter talks D-Bus to logind, impossible from Lua: loginctl gives the same data.
-- It publishes a count per (seat, remote, type, class) combination; here one count per type,
-- per class and for remote sessions. Types and classes beyond node_exporter's known values
-- (systemd >= 256 adds "manager", "user-early"...) get their own count when present.
local list = lunasense.run(loginctl .. " list-sessions --no-legend")
if list then
	local ids = {}
	for line in list:gmatch("[^\n]+") do
		local id = line:match("^%s*(%S+)")
		if id and id:match("^[%w_-]+$") then
			ids[#ids + 1] = id
		end
	end

	local types = { "other", "unspecified", "tty", "x11", "wayland", "mir", "web" }
	local classes = { "other", "user", "greeter", "lock-screen", "background" }
	local type_counts, class_counts = {}, {}
	for _, name in ipairs(types) do
		type_counts[name] = 0
	end
	for _, name in ipairs(classes) do
		class_counts[name] = 0
	end
	local remote = 0
	local function count(counts, order, name)
		if name == nil or name == "" then
			name = "other"
		end
		if not counts[name] then
			counts[name] = 0
			order[#order + 1] = name
		end
		counts[name] = counts[name] + 1
	end

	-- One command for all the sessions: blocks of properties separated by empty lines.
	-- It fails when a session ended since list-sessions, the others are still printed: `|| true`.
	if #ids > 0 then
		local details = lunasense.run(
			loginctl .. " show-session " .. table.concat(ids, " ") .. " -p Type -p Class -p Remote 2>/dev/null || true"
		) or ""
		for block in (details .. "\n\n"):gmatch("(.-)\n\n") do
			if block:find("=", 1, true) then
				count(type_counts, types, block:match("Type=([^\n]*)"))
				count(class_counts, classes, block:match("Class=([^\n]*)"))
				if block:match("Remote=yes") then
					remote = remote + 1
				end
			end
		end
	end

	lunasense.add{ id = "logind_sessions", name = "Login sessions", value = #ids }
	lunasense.add{ id = "logind_sessions_remote", name = "Login sessions remote", value = remote }
	for _, name in ipairs(types) do
		lunasense.add{ id = lunasense.id("logind", "sessions", "type", name), name = "Login sessions type " .. name, value = type_counts[name] }
	end
	for _, name in ipairs(classes) do
		lunasense.add{ id = lunasense.id("logind", "sessions", "class", name), name = "Login sessions class " .. name, value = class_counts[name] }
	end
end
