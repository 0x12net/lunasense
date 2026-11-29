-- runit: state of the runit services and time since their last change
-- Source: <service directory>/*/supervise/status

-- Settings
local service_dir = lunasense.setting("service_dir", "/etc/service")
local max_values = lunasense.setting("max_values", 1000)

-- supervise/status, written by runsv (runit's runsv.c, read the same way by node_exporter):
-- 12 bytes TAI64N time of the last change, pid (4 bytes little endian), paused, want ('u'/'d'),
-- term, state (0 down, 1 run, 2 finish). runsv creates supervise/ with mode 0700: for an
-- unprivileged daemon only its own services (a runsvdir of that user) give values.
local states = { [0] = "down", [1] = "run", [2] = "finish" }
-- TAI64 label of the Unix time 0: 2^62 + 10 s (the TAI - UTC offset of 1970, as runit's tai_now)
local tai_epoch = 4611686018427387914

local function read_binary(path)
	local file = io.open(path, "rb")
	if not file then
		return nil
	end
	local content = file:read("a")
	file:close()
	return content
end

for _, name in ipairs(lunasense.list(service_dir)) do
	if #sensor.values >= max_values - 1 then
		break
	end
	local path = service_dir .. "/" .. name .. "/supervise/status"
	local status = not name:match("^%.") and read_binary(path)
	if status then
		if #status ~= 20 then
			error("unexpected size of " .. path .. ": " .. #status .. " bytes")
		end
		local seconds, _, _, _, _, _, state = string.unpack(">I8I4<I4BBBB", status)
		state = states[state]
		if not state then
			error("unexpected state in " .. path)
		end
		local label = "Runit " .. name .. " "
		lunasense.add{ id = lunasense.id("runit", name, "state"), name = label .. "state", value = state }
		local duration = os.time() - (seconds - tai_epoch)
		lunasense.add{
			id = lunasense.id("runit", name, "duration"),
			name = label .. "time in state",
			value = duration >= 0 and duration or nil,
			unit = "s",
			class = "duration",
		}
	end
end
