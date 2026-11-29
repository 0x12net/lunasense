-- diskstats: read and write throughput and totals, operations per second, latency and busy time per block device
-- Source: /proc/diskstats
-- Settings
local diskstats_path = lunasense.setting("diskstats_path", "/proc/diskstats")
-- node_exporter default device exclude: ^(z?ram|loop|fd|(h|s|v|xv)d[a-z]|nvme\d+n\d+p)\d+$
-- (RAM disks, loop devices, floppies and partitions), as Lua patterns. Also the device
-- mapper devices dm-N (LVM volumes, dm-crypt, multipath maps), which node_exporter
-- keeps: their I/O is already counted on the disks below them.
local device_exclude = lunasense.setting("device_exclude", {
	"^z?ram%d+$",
	"^loop%d+$",
	"^fd%d+$",
	"^[hsv]d[a-z]%d+$",
	"^xvd[a-z]%d+$",
	"^nvme%d+n%d+p%d+$",
	"^dm%-%d+$",
})
-- Sectors of /proc/diskstats are always 512 bytes
local sector_size = lunasense.setting("sector_size", 512)
-- Paths of multipath devices are skipped when their multipath device (dm-N) is published:
-- it has the total (node_exporter has no such default)
local sys_block_path = lunasense.setting("sys_block_path", "/sys/block")
local skip_multipath_paths = lunasense.setting("skip_multipath_paths", true)
-- At most this many devices (9 values each)
local max_devices = lunasense.setting("max_devices", 100)

local function matches_exclude(device)
	for _, pattern in ipairs(device_exclude) do
		if device:find(pattern) then
			return true
		end
	end
	return false
end

-- Devices used as paths by a multipath map ("mpath-" uuid; LVM or crypt maps are kept)
local multipath_paths = {}
if skip_multipath_paths then
	for _, dm in ipairs(lunasense.list(sys_block_path)) do
		-- With dm-N excluded (the default), the paths are the only view of the disk: kept.
		local uuid = dm:find("^dm%-") and not matches_exclude(dm)
			and lunasense.read(sys_block_path .. "/" .. dm .. "/dm/uuid")
		if uuid and uuid:find("^mpath%-") then
			for _, slave in ipairs(lunasense.list(sys_block_path .. "/" .. dm .. "/slaves")) do
				multipath_paths[slave] = true
			end
		end
	end
end

local function excluded(device)
	return multipath_paths[device] or matches_exclude(device)
end

local devices = 0
for line in lunasense.lines(diskstats_path) do
	-- major minor name, then at least 11 counters (more on recent kernels)
	local fields = {}
	for field in line:gmatch("%S+") do
		fields[#fields + 1] = field
	end
	if #fields < 14 then
		error("unexpected line in " .. diskstats_path .. ": " .. line)
	end
	local device = fields[3]
	if not excluded(device) and devices < max_devices then
		devices = devices + 1
		local reads = tonumber(fields[4])
		local read_sectors = tonumber(fields[6])
		local read_ms = tonumber(fields[7])
		local writes = tonumber(fields[8])
		local write_sectors = tonumber(fields[10])
		local write_ms = tonumber(fields[11])
		local io_ms = tonumber(fields[13])
		local function key(field)
			return lunasense.id("diskstats", device, field)
		end
		lunasense.add{
			id = key("read"),
			name = "Disk " .. device .. " read",
			value = lunasense.round(lunasense.rate(key("read"), read_sectors * sector_size)),
			unit = "B/s",
			class = "data_rate",
		}
		lunasense.add{
			id = key("write"),
			name = "Disk " .. device .. " write",
			value = lunasense.round(lunasense.rate(key("write"), write_sectors * sector_size)),
			unit = "B/s",
			class = "data_rate",
		}
		lunasense.add{
			id = key("reads"),
			name = "Disk " .. device .. " reads",
			value = lunasense.round(lunasense.rate(key("reads"), reads), 2),
			unit = "/s",
		}
		lunasense.add{
			id = key("writes"),
			name = "Disk " .. device .. " writes",
			value = lunasense.round(lunasense.rate(key("writes"), writes), 2),
			unit = "/s",
		}
		-- Bytes since the boot: Home Assistant makes daily or monthly totals of them
		-- (worn SSDs, volumes billed by the write), exact even when runs are missed.
		lunasense.add{
			id = key("read_total"),
			name = "Disk " .. device .. " read total",
			value = read_sectors * sector_size,
			unit = "B",
			class = "data_size",
			state_class = "total_increasing",
		}
		lunasense.add{
			id = key("write_total"),
			name = "Disk " .. device .. " write total",
			value = write_sectors * sector_size,
			unit = "B",
			class = "data_size",
			state_class = "total_increasing",
		}
		-- Average time of an operation since the previous run, like the await of
		-- iostat: the quality of the storage, which the throughput does not show.
		-- 0 without operations, so that an idle disk keeps a value.
		local function latency(name, time_ms, count)
			local time_delta = lunasense.delta(key(name .. "_time"), time_ms)
			local count_delta = lunasense.delta(key(name .. "_count"), count)
			if time_delta == nil or count_delta == nil then
				return nil
			end
			return count_delta > 0 and lunasense.round(time_delta / count_delta, 2) or 0
		end
		lunasense.add{
			id = key("read_latency"),
			name = "Disk " .. device .. " read latency",
			value = latency("read", read_ms, reads),
			unit = "ms",
			class = "duration",
		}
		lunasense.add{
			id = key("write_latency"),
			name = "Disk " .. device .. " write latency",
			value = latency("write", write_ms, writes),
			unit = "ms",
			class = "duration",
		}
		-- Milliseconds spent doing I/O per second of time, as a percentage
		local busy = lunasense.rate(key("busy"), io_ms)
		lunasense.add{
			id = key("busy"),
			name = "Disk " .. device .. " busy",
			value = busy and lunasense.round(math.min(busy / 10, 100), 1),
			unit = "%",
		}
	end
end
