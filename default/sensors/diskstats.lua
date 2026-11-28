-- diskstats: read and write throughput, operations per second and busy time per block device
-- Source: /proc/diskstats
-- Settings
local diskstats_path = "/proc/diskstats"
-- node_exporter default device exclude: ^(z?ram|loop|fd|(h|s|v|xv)d[a-z]|nvme\d+n\d+p)\d+$
-- (RAM disks, loop devices, floppies and partitions), as Lua patterns
local device_exclude = {
	"^z?ram%d+$",
	"^loop%d+$",
	"^fd%d+$",
	"^[hsv]d[a-z]%d+$",
	"^xvd[a-z]%d+$",
	"^nvme%d+n%d+p%d+$",
}
-- Sectors of /proc/diskstats are always 512 bytes
local sector_size = 512
-- Paths of multipath devices are skipped: their multipath device (dm-N) has the total
-- (node_exporter has no such default)
local sys_block_path = "/sys/block"
local skip_multipath_paths = true
-- At most this many devices (5 values each)
local max_devices = 100

-- Devices used as paths by a multipath map ("mpath-" uuid; LVM or crypt maps are kept)
local multipath_paths = {}
if skip_multipath_paths then
	for _, dm in ipairs(lunasense.list(sys_block_path)) do
		local uuid = dm:find("^dm%-") and lunasense.read(sys_block_path .. "/" .. dm .. "/dm/uuid")
		if uuid and uuid:find("^mpath%-") then
			for _, slave in ipairs(lunasense.list(sys_block_path .. "/" .. dm .. "/slaves")) do
				multipath_paths[slave] = true
			end
		end
	end
end

local function excluded(device)
	if multipath_paths[device] then
		return true
	end
	for _, pattern in ipairs(device_exclude) do
		if device:find(pattern) then
			return true
		end
	end
	return false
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
		local writes = tonumber(fields[8])
		local write_sectors = tonumber(fields[10])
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
