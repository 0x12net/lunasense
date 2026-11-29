-- infiniband: state, rate, traffic and error rates of the InfiniBand (and RoCE/iWARP) ports
-- Source: /sys/class/infiniband/<device>/{fw_ver,ports/<port>/{state,phys_state,rate,counters/*,counters_ext/*}}
-- Settings
local infiniband_dir = lunasense.setting("infiniband_dir", "/sys/class/infiniband")
-- Devices to ignore (exact names); node_exporter has no device filter by default.
local device_exclude = lunasense.setting("device_exclude", {})

-- Port counters published as rates per second: file, id, name, multiplier
-- (port_*_data counts octets divided by 4)
local counters = {
	{ "port_rcv_data", "rx_bytes", "received", 4, "B/s", "data_rate" },
	{ "port_xmit_data", "tx_bytes", "transmitted", 4, "B/s", "data_rate" },
	{ "port_rcv_packets", "rx_packets", "received packets", 1 },
	{ "port_xmit_packets", "tx_packets", "transmitted packets", 1 },
	{ "port_rcv_errors", "rx_errors", "receive errors", 1 },
	{ "port_rcv_discards", "rx_discards", "receive discards", 1 },
	{ "port_xmit_discards", "tx_discards", "transmit discards", 1 },
	{ "port_rcv_constraint_errors", "rx_constraint_errors", "receive constraint errors", 1 },
	{ "port_xmit_constraint_errors", "tx_constraint_errors", "transmit constraint errors", 1 },
	{ "port_rcv_remote_physical_errors", "rx_remote_physical_errors", "remote physical errors", 1 },
	{ "port_rcv_switch_relay_errors", "rx_switch_relay_errors", "switch relay errors", 1 },
	{ "port_xmit_wait", "tx_wait", "transmit wait", 1 },
	{ "symbol_error", "symbol_errors", "symbol errors", 1 },
	{ "link_downed", "link_downed", "link downed", 1 },
	{ "link_error_recovery", "link_error_recovery", "link error recoveries", 1 },
	{ "local_link_integrity_errors", "local_link_integrity_errors", "link integrity errors", 1 },
	{ "excessive_buffer_overrun_errors", "buffer_overrun_errors", "buffer overruns", 1 },
	{ "VL15_dropped", "vl15_dropped", "VL15 dropped", 1 },
}
-- 64 bit variants in counters_ext, used when counters/ lacks the file
local extended = {
	port_rcv_data = "port_rcv_data_64",
	port_xmit_data = "port_xmit_data_64",
	port_rcv_packets = "port_rcv_packets_64",
	port_xmit_packets = "port_xmit_packets_64",
}

local excluded = {}
for _, name in ipairs(device_exclude) do
	excluded[name] = true
end

-- "4: ACTIVE" -> "ACTIVE"
local function state_text(text)
	return text and (text:match("^%s*%d+:%s*(.-)%s*$") or text)
end

for _, device in ipairs(lunasense.list(infiniband_dir)) do
	if not excluded[device] then
		local base = infiniband_dir .. "/" .. device
		local firmware = lunasense.read(base .. "/fw_ver")
		if firmware then
			lunasense.add({
				id = lunasense.id("infiniband", device, "firmware"),
				name = "InfiniBand " .. device .. " firmware",
				value = firmware,
			})
		end
		for _, port in ipairs(lunasense.list(base .. "/ports")) do
			local dir = base .. "/ports/" .. port
			local label = "InfiniBand " .. device .. " port " .. port .. " "
			lunasense.add({
				id = lunasense.id("infiniband", device, port, "state"),
				name = label .. "state",
				value = state_text(lunasense.read(dir .. "/state")),
			})
			lunasense.add({
				id = lunasense.id("infiniband", device, port, "physical_state"),
				name = label .. "physical state",
				value = state_text(lunasense.read(dir .. "/phys_state")),
			})
			-- "40 Gb/sec (4X QDR)"
			local rate = lunasense.read(dir .. "/rate")
			rate = rate and tonumber(rate:match("^%s*([%d.]+)"))
			if rate then
				lunasense.add({
					id = lunasense.id("infiniband", device, port, "rate"),
					name = label .. "rate",
					value = rate,
					unit = "Gbit/s",
					class = "data_rate",
				})
			end
			for _, counter in ipairs(counters) do
				-- Some drivers write "N/A (no PMA)": no value
				local value = lunasense.number(dir .. "/counters/" .. counter[1])
				if value == nil and extended[counter[1]] then
					value = lunasense.number(dir .. "/counters_ext/" .. extended[counter[1]])
				end
				if value then
					local id = lunasense.id("infiniband", device, port, counter[2])
					lunasense.add({
						id = id,
						name = label .. counter[3],
						value = lunasense.round(lunasense.rate(id, value * counter[4]), 2),
						unit = counter[5] or "/s",
						class = counter[6],
					})
				end
			end
		end
	end
end
