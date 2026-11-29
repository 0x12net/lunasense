-- qdisc: traffic of the root queueing discipline of each network interface: bytes, packets, drops per second, queue length
-- Source: tc -s -j qdisc show (iproute2)
-- Settings
-- Network sizes in MB, not in GB (the size_unit setting overrides it)
lunasense.size_unit = "MB"
local tc_command = lunasense.setting("tc_command", "tc -s -j qdisc show")
-- Interfaces to ignore (Lua patterns). node_exporter has no such default: container (veth) and
-- VM (vnet, tap) interfaces would give 8 values each on container and VM hosts.
local device_exclude = lunasense.setting("device_exclude", { "^veth", "^vnet", "^tap" })
-- Kinds of qdisc to ignore: "noqueue" (virtual interfaces) has no queue and counts nothing.
local kind_exclude = lunasense.setting("kind_exclude", { noqueue = true })

local function excluded(name)
	for _, pattern in ipairs(device_exclude) do
		if name:find(pattern) then
			return true
		end
	end
	return false
end

local output = lunasense.run(tc_command)
if output == nil then
	-- tc missing or failing
	return
end

-- The JSON is an array of objects, each starting with "kind" and holding a nested "options" object.
-- The fields needed are plain numbers and strings: a pattern search per object is enough.
local starts = {}
local position = 1
while true do
	local start = output:find('{"kind":"', position, true)
	if not start then
		break
	end
	starts[#starts + 1] = start
	position = start + 1
end
local seen = {}
for index, start in ipairs(starts) do
	local object = output:sub(start, (starts[index + 1] or #output + 1) - 1)
	local kind = object:match('^{"kind":"([^"]*)"')
	local device = object:match('"dev":"([^"]*)"')
	local root = object:find('"root":true', 1, true) ~= nil
	if kind and device and root and not kind_exclude[kind] and not excluded(device) and not seen[device] then
		seen[device] = true
		local function number(key)
			return tonumber(object:match('[,{]"' .. key .. '":(%d+)'))
		end
		local label = "Qdisc " .. device .. " "
		local function rate(key, field, name, unit, class)
			local id = lunasense.id("qdisc", device, field)
			local value = number(key)
			if value then
				lunasense.add({
					id = id,
					name = label .. name,
					value = lunasense.round(lunasense.rate(id, value), 2),
					unit = unit,
					class = class,
				})
			end
		end
		lunasense.add({ id = lunasense.id("qdisc", device, "kind"), name = label .. "kind", value = kind })
		rate("bytes", "bytes", "sent", "B/s", "data_rate")
		rate("packets", "packets", "sent packets", "/s")
		rate("drops", "drops", "drops", "/s")
		rate("requeues", "requeues", "requeues", "/s")
		rate("overlimits", "overlimits", "overlimits", "/s")
		lunasense.add({
			id = lunasense.id("qdisc", device, "current_queue_length"),
			name = label .. "queue length",
			value = number("qlen"),
		})
		lunasense.add({
			id = lunasense.id("qdisc", device, "backlog"),
			name = label .. "backlog",
			value = number("backlog"),
			unit = "B",
			class = "data_size",
		})
	end
end
