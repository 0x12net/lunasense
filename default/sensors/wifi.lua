-- wifi: wireless link quality, signal, connection, frequency, bitrates and station traffic of the WiFi interfaces
-- Source: /sys/class/net/<interface>/uevent, /proc/net/wireless, iw dev <interface> link, iw dev <interface> station dump
-- Settings
local net_dir = lunasense.setting("net_dir", "/sys/class/net")
local wireless_path = lunasense.setting("wireless_path", "/proc/net/wireless")
-- Commands, %s is the interface; without iw only the /proc/net/wireless values are published
local link_command = lunasense.setting("link_command", "iw dev %s link")
local station_command = lunasense.setting("station_command", "iw dev %s station dump")
-- Interfaces to ignore (Lua patterns)
local device_exclude = lunasense.setting("device_exclude", {})

local function excluded(name)
	for _, pattern in ipairs(device_exclude) do
		if name:find(pattern) then
			return true
		end
	end
	return false
end

-- /proc/net/wireless: " wlan0: 0000   54.  -56.  -256  0 0 0 0 16  0"
local wireless = {}
for line in lunasense.lines(wireless_path) do
	local device, rest = line:match("^%s*([^%s:|]+):(.*)$")
	if device then
		local values = {}
		for word in rest:gmatch("%S+") do
			values[#values + 1] = tonumber((word:gsub("%.$", "")))
		end
		wireless[device] = { quality = values[2], level = values[3], noise = values[4] }
	end
end

for _, device in ipairs(lunasense.list(net_dir)) do
	local uevent = lunasense.read(net_dir .. "/" .. device .. "/uevent")
	local is_wifi = wireless[device] ~= nil or (uevent and uevent:find("DEVTYPE=wlan", 1, true))
	if is_wifi and device:find("^[%w_.:-]+$") and not excluded(device) then
		local label = "WiFi " .. device .. " "
		local info = wireless[device]
		if info then
			lunasense.add({
				id = lunasense.id("wifi", device, "link_quality"),
				name = label .. "link quality",
				value = info.quality,
			})
			-- Level and noise are in dBm on current drivers; 0 and -256 mean no value
			if info.level and info.level < 0 and info.level > -256 then
				lunasense.add({
					id = lunasense.id("wifi", device, "signal"),
					name = label .. "signal",
					value = info.level,
					unit = "dBm",
					class = "signal_strength",
				})
			end
			if info.noise and info.noise < 0 and info.noise > -256 then
				lunasense.add({
					id = lunasense.id("wifi", device, "noise"),
					name = label .. "noise",
					value = info.noise,
					unit = "dBm",
					class = "signal_strength",
				})
			end
		end

		local link = lunasense.run(string.format(link_command, device))
		if link then
			local connected = link:find("^Connected to") ~= nil
			lunasense.add({ id = lunasense.id("wifi", device, "connected"), name = label .. "connected", value = connected })
			lunasense.add({
				id = lunasense.id("wifi", device, "ssid"),
				name = label .. "SSID",
				value = connected and (link:match("\n%s*SSID: ([^\n]*)") or "") or "none",
			})
			if connected then
				lunasense.add({
					id = lunasense.id("wifi", device, "frequency"),
					name = label .. "frequency",
					value = tonumber(link:match("\n%s*freq: ([%d.]+)")),
					unit = "MHz",
					class = "frequency",
				})
				lunasense.add({
					id = lunasense.id("wifi", device, "rx_bitrate"),
					name = label .. "receive bitrate",
					value = tonumber(link:match("\n%s*rx bitrate: ([%d.]+)")),
					unit = "Mbit/s",
					class = "data_rate",
				})
				lunasense.add({
					id = lunasense.id("wifi", device, "tx_bitrate"),
					name = label .. "transmit bitrate",
					value = tonumber(link:match("\n%s*tx bitrate: ([%d.]+)")),
					unit = "Mbit/s",
					class = "data_rate",
				})
			end
		end

		-- Stations: the access point in client mode, the clients in AP mode; summed
		local dump = lunasense.run(string.format(station_command, device))
		if dump then
			local stations = 0
			local sums = { rx_bytes = 0, tx_bytes = 0, tx_retries = 0, tx_failed = 0, beacon_loss = 0 }
			for line in dump:gmatch("[^\n]+") do
				if line:find("^Station ") then
					stations = stations + 1
				else
					local key, value = line:match("^%s+([%a ]+):%s+(%d+)")
					if key then
						key = key:gsub(" ", "_")
						if sums[key] then
							sums[key] = sums[key] + tonumber(value)
						end
					end
				end
			end
			lunasense.add({ id = lunasense.id("wifi", device, "stations"), name = label .. "stations", value = stations })
			local rates = {
				{ "rx_bytes", "received", "B/s", "data_rate" },
				{ "tx_bytes", "transmitted", "B/s", "data_rate" },
				{ "tx_retries", "transmit retries", "/s" },
				{ "tx_failed", "transmit failures", "/s" },
				{ "beacon_loss", "beacon losses", "/s" },
			}
			for _, rate in ipairs(rates) do
				local id = lunasense.id("wifi", device, rate[1])
				lunasense.add({
					id = id,
					name = label .. rate[2],
					value = lunasense.round(lunasense.rate(id, sums[rate[1]]), 2),
					unit = rate[3],
					class = rate[4],
				})
			end
		end
	end
end
