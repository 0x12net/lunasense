-- tapestats: read and write throughput, operations per second, busy time and outstanding I/O per SCSI tape drive
-- Source: /sys/class/scsi_tape/st*/stats/*
-- Settings
local scsi_tape_path = lunasense.setting("scsi_tape_path", "/sys/class/scsi_tape")
-- Lua pattern of devices to ignore (node_exporter default "^$": none)
local ignored_devices = lunasense.setting("ignored_devices", nil)

for _, tape in ipairs(lunasense.list(scsi_tape_path)) do
	-- st0 only: nst0, st0a, st0l, st0m are other views of the same drive
	local stats = scsi_tape_path .. "/" .. tape .. "/stats/"
	local in_flight = tape:find("^st%d+$") and not (ignored_devices and tape:find(ignored_devices))
		and lunasense.number(stats .. "in_flight")
	if in_flight then
		local function key(field)
			return lunasense.id("tapestats", tape, field)
		end
		local name = "Tape " .. tape
		local function add_rate(field, label, file, unit, class, digits)
			lunasense.add{
				id = key(field),
				name = name .. " " .. label,
				value = lunasense.round(lunasense.rate(key(field), lunasense.number(stats .. file)), digits),
				unit = unit,
				class = class,
			}
		end
		add_rate("read", "read", "read_byte_cnt", "B/s", "data_rate")
		add_rate("write", "write", "write_byte_cnt", "B/s", "data_rate")
		add_rate("reads", "reads", "read_cnt", "/s", nil, 2)
		add_rate("writes", "writes", "write_cnt", "/s", nil, 2)
		add_rate("others", "other operations", "other_cnt", "/s", nil, 2)
		add_rate("residuals", "residuals", "resid_cnt", "/s", nil, 2)
		-- Nanoseconds of I/O per second of time, as a percentage
		local busy = lunasense.rate(key("busy"), lunasense.number(stats .. "io_ns"))
		lunasense.add{
			id = key("busy"),
			name = name .. " busy",
			value = busy and lunasense.round(math.min(busy / 1e7, 100), 1),
			unit = "%",
		}
		lunasense.add{ id = key("io_now"), name = name .. " I/O in progress", value = in_flight }
	end
end
