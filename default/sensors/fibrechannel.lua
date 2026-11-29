-- fibrechannel: port state and speed, frame and data rates, error counts per Fibre Channel host
-- Source: /sys/class/fc_host/<host>/{port_state,speed,port_type,statistics/*}
-- Settings
local fc_host_path = lunasense.setting("fc_host_path", "/sys/class/fc_host")
-- Error counters, published as totals (rare events, a rate would almost always be 0)
local error_counters = lunasense.setting("error_counters", {
	{ "error_frames", "error frames" },
	{ "invalid_crc_count", "invalid CRC" },
	{ "invalid_tx_word_count", "invalid TX words" },
	{ "link_failure_count", "link failures" },
	{ "loss_of_sync_count", "loss of sync" },
	{ "loss_of_signal_count", "loss of signal" },
	{ "nos_count", "NOS" },
	{ "fcp_packet_aborts", "FCP packet aborts" },
	{ "dumped_frames", "dumped frames" },
})

-- Counters are hexadecimal ("0x1f"); all bits set (shown as -1 by Lua) means not supported by the driver
local function counter(path)
	local text = lunasense.read(path)
	local value = text and tonumber(text:match("^%s*(%S+)"))
	if value == nil or value < 0 then
		return nil
	end
	return value
end

local function trimmed(path)
	local text = lunasense.read(path)
	return text and text:match("^%s*(.-)%s*$")
end

for _, host in ipairs(lunasense.list(fc_host_path)) do
	local path = fc_host_path .. "/" .. host
	local state = trimmed(path .. "/port_state")
	if state then
		local function key(...)
			return lunasense.id("fibrechannel", host, ...)
		end
		local name = "Fibre Channel " .. host
		lunasense.add{ id = key("port_state"), name = name .. " port state", value = state }
		lunasense.add{ id = key("speed"), name = name .. " speed", value = trimmed(path .. "/speed") }
		lunasense.add{ id = key("port_type"), name = name .. " port type", value = trimmed(path .. "/port_type") }

		local statistics = path .. "/statistics/"
		local function add_rate(field, label, value, unit, class, digits)
			lunasense.add{
				id = key(field),
				name = name .. " " .. label,
				value = lunasense.round(lunasense.rate(key(field), value), digits),
				unit = unit,
				class = class,
			}
		end
		add_rate("rx_frames", "received frames", counter(statistics .. "rx_frames"), "/s", nil, 1)
		add_rate("tx_frames", "transmitted frames", counter(statistics .. "tx_frames"), "/s", nil, 1)
		-- Words are 4 bytes
		local rx_words = counter(statistics .. "rx_words")
		local tx_words = counter(statistics .. "tx_words")
		add_rate("rx", "received", rx_words and rx_words * 4, "B/s", "data_rate")
		add_rate("tx", "transmitted", tx_words and tx_words * 4, "B/s", "data_rate")
		for _, entry in ipairs(error_counters) do
			lunasense.add{
				id = key(entry[1]),
				name = name .. " " .. entry[2],
				value = counter(statistics .. entry[1]),
				state_class = "total_increasing",
			}
		end
	end
end
