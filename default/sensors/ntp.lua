-- ntp: state of the NTP synchronization: server, stratum, leap status, root delay and dispersion, offset, sanity
-- Source: `chronyc tracking` (chrony), else `timedatectl show-timesync --all` (systemd-timesyncd)

-- Settings
local chronyc = lunasense.setting("chronyc", "chronyc")
local timedatectl = lunasense.setting("timedatectl", "timedatectl")
-- node_exporter --collector.ntp.max-distance: maximum root distance of a sane server.
local max_distance = lunasense.setting("max_distance", 3.46608)

-- node_exporter sends its own NTP query to a server (127.0.0.1 by default); Lua has no UDP
-- socket: the values are those of the local NTP daemon about its current server instead.
-- No daemon or tool means no values.
local leap_names = { [0] = "normal", [1] = "insert second", [2] = "delete second", [3] = "not synchronised" }

-- "34.744ms", "900us", "1min 4.5s" (systemd time spans) -> seconds
local units = { ns = 1e-9, us = 1e-6, ["µs"] = 1e-6, ms = 1e-3, s = 1, min = 60, h = 3600, d = 86400, w = 604800 }
local function timespan(text)
	if not text then
		return nil
	end
	local total
	for number, unit in text:gmatch("([%d.]+)%s*([^%d%s.]*)") do
		local scale = units[unit == "" and "s" or unit]
		if not scale or not tonumber(number) then
			return nil
		end
		total = (total or 0) + tonumber(number) * scale
	end
	return total
end

local months = { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }

local server, stratum, leap, root_delay, root_dispersion, offset, jitter, poll, reference
local tracking = lunasense.run(chronyc .. " tracking")
if tracking and tracking:find("Stratum", 1, true) then
	local fields = {}
	for line in tracking:gmatch("[^\n]+") do
		local key, value = line:match("^(.-)%s*:%s*(.-)%s*$")
		if key then
			fields[key] = value
		end
	end
	-- "C0A80101 (ntp.example.org)"
	-- "00000000 ()" when not synchronised: no server
	server = fields["Reference ID"] and (fields["Reference ID"]:match("%((.-)%)") or fields["Reference ID"])
	if server == "" then
		server = nil
	end
	stratum = tonumber(fields["Stratum"] or "")
	leap = fields["Leap status"] and fields["Leap status"]:lower()
	root_delay = tonumber((fields["Root delay"] or ""):match("^[%d.]+") or "")
	root_dispersion = tonumber((fields["Root dispersion"] or ""):match("^[%d.]+") or "")
	-- Offset of the last measurement, like node_exporter: positive when the local clock is behind the
	-- server. chrony's "Last offset" is positive when the local clock is ahead: negated.
	offset = tonumber((fields["Last offset"] or ""):match("^[+-]?[%d.]+") or "")
	offset = offset and (offset == 0 and 0 or -offset)
	jitter = tonumber((fields["RMS offset"] or ""):match("^[%d.]+") or "")
	poll = tonumber((fields["Update interval"] or ""):match("^[%d.]+") or "")
	-- "Thu Dec 05 10:00:00 2024", in UTC
	local month, day, time, year = (fields["Ref time (UTC)"] or ""):match("^%a+ (%a+) +(%d+) ([%d:]+) (%d+)$")
	if month and months[month] and year ~= "1970" then
		reference = string.format("%s-%02d-%02dT%s+00:00", year, months[month], tonumber(day), time)
	end
else
	-- NTPMessage={ Leap=0, Version=4, Mode=4, Stratum=2, ..., RootDelay=34.744ms, RootDispersion=900us, ..., Jitter=20.958ms }
	local timesync = lunasense.run(timedatectl .. " show-timesync --all") or ""
	local message = timesync:match("NTPMessage={(.-)}")
	if message then
		local name = timesync:match("ServerName=([^\n]*)")
		local address = timesync:match("ServerAddress=([^\n]*)")
		server = (name and name ~= "") and name or address
		if server == "" then
			server = nil
		end
		stratum = tonumber(message:match("Stratum=(%d+)") or "")
		local leap_number = tonumber(message:match("Leap=(%d+)") or "")
		leap = leap_number and leap_names[leap_number]
		root_delay = timespan(message:match("RootDelay=([^,}]+)"))
		root_dispersion = timespan(message:match("RootDispersion=([^,}]+)"))
		jitter = timespan(message:match("Jitter=([^,}]+)"))
		poll = timespan(timesync:match("PollIntervalUSec=([^\n]*)"))
	end
end

local function add(id, name, value, unit, class)
	if value ~= nil then
		lunasense.add{ id = id, name = name, value = value, unit = unit, class = class }
	end
end
add("ntp_server", "NTP server", server)
add("ntp_stratum", "NTP stratum", stratum)
add("ntp_leap", "NTP leap status", leap)
add("ntp_root_delay", "NTP root delay", root_delay, "s", "duration")
add("ntp_root_dispersion", "NTP root dispersion", root_dispersion, "s", "duration")
add("ntp_offset", "NTP offset", offset, "s", "duration")
add("ntp_jitter", "NTP jitter", jitter, "s", "duration")
add("ntp_poll_interval", "NTP poll interval", poll, "s", "duration")
add("ntp_reference_time", "NTP reference time", reference, nil, "timestamp")
-- Sanity like node_exporter (RFC 5905): synchronized, valid stratum, root distance below the maximum.
if stratum and leap and root_delay and root_dispersion then
	add("ntp_sanity", "NTP sanity", leap ~= "not synchronised" and stratum > 0 and stratum < 16
		and root_delay / 2 + root_dispersion <= max_distance)
end
