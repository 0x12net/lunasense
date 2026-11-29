-- drbd: connection state, roles, disk states, network and disk throughput, pending requests and out of sync data per DRBD device
-- Source: /proc/drbd (DRBD 8.x format)
-- Settings
local drbd_path = lunasense.setting("drbd_path", "/proc/drbd")

local device
local function key(...)
	return lunasense.id("drbd", device, ...)
end

local function add_rate(field, label, counter)
	-- Network and disk counters are in KiB
	lunasense.add{
		id = key(field),
		name = "DRBD " .. device .. " " .. label,
		value = counter and lunasense.round(lunasense.rate(key(field), counter * 1024)),
		unit = "B/s",
		class = "data_rate",
	}
end

for line in lunasense.lines(drbd_path) do
	-- " 1: cs:Connected ro:Primary/Secondary ds:UpToDate/UpToDate C r-----"
	local minor, rest = line:match("^%s*(%d+):%s+(cs:.*)$")
	if minor then
		device = "drbd" .. minor
		local fields = {}
		for name, value in rest:gmatch("(%a+):(%S+)") do
			fields[name] = value
		end
		local name = "DRBD " .. device
		lunasense.add{ id = key("connection"), name = name .. " connection state", value = fields.cs }
		lunasense.add{ id = key("connected"), name = name .. " connected", value = fields.cs == "Connected" }
		local local_role, remote_role = (fields.ro or ""):match("^([^/]+)/([^/]+)$")
		lunasense.add{ id = key("role"), name = name .. " role", value = local_role }
		lunasense.add{ id = key("peer_role"), name = name .. " peer role", value = remote_role }
		local local_disk, remote_disk = (fields.ds or ""):match("^([^/]+)/([^/]+)$")
		lunasense.add{ id = key("disk_state"), name = name .. " disk state", value = local_disk }
		lunasense.add{ id = key("peer_disk_state"), name = name .. " peer disk state", value = remote_disk }
	elseif device and line:find("^%s+ns:") then
		-- "    ns:17324442 nr:10961011 dw:28263521 dr:118696670 al:1100 bm:221 lo:0 pe:0 ua:0 ap:0 ep:1 wo:d oos:0"
		local fields = {}
		for name, value in line:gmatch("(%a+):(%d+)") do
			fields[name] = tonumber(value)
		end
		add_rate("network_sent", "network sent", fields.ns)
		add_rate("network_received", "network received", fields.nr)
		add_rate("disk_written", "disk written", fields.dw)
		add_rate("disk_read", "disk read", fields.dr)
		local name = "DRBD " .. device
		lunasense.add{ id = key("local_pending"), name = name .. " local pending", value = fields.lo }
		lunasense.add{ id = key("remote_pending"), name = name .. " remote pending", value = fields.pe }
		lunasense.add{ id = key("remote_unacknowledged"), name = name .. " remote unacknowledged", value = fields.ua }
		lunasense.add{ id = key("application_pending"), name = name .. " application pending", value = fields.ap }
		lunasense.add{
			id = key("out_of_sync"),
			name = name .. " out of sync",
			value = fields.oos and fields.oos * 1024,
			unit = "B",
			class = "data_size",
		}
	end
end
