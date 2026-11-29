-- filesystem: size, free and available space, used %, inodes (total, free, used %) and read-only state per mount point
-- Source: df (one call per run, under a time limit), /proc/self/mounts for the read-only flag
-- Settings
local mounts_path = lunasense.setting("mounts_path", "/proc/self/mounts")
-- node_exporter default mount point exclude:
-- ^/(dev|proc|run/credentials/.+|sys|var/lib/docker/.+|var/lib/containers/storage/.+)($|/)
local mount_points_exclude = lunasense.setting("mount_points_exclude", {
	"^/dev$",
	"^/dev/",
	"^/proc$",
	"^/proc/",
	"^/sys$",
	"^/sys/",
	"^/run/credentials/.",
	"^/var/lib/docker/.",
	"^/var/lib/containers/storage/.",
	-- Not in node_exporter: Kubernetes pod volumes (several tmpfs mounts per pod)
	"^/var/lib/kubelet/",
})
-- node_exporter default filesystem types exclude
local fs_types_exclude = lunasense.setting("fs_types_exclude", {
	autofs = true, binfmt_misc = true, bpf = true, cgroup = true, cgroup2 = true, configfs = true,
	debugfs = true, devpts = true, devtmpfs = true, fusectl = true, hugetlbfs = true, iso9660 = true,
	mqueue = true, nsfs = true, overlay = true, proc = true, procfs = true, pstore = true,
	rpc_pipefs = true, securityfs = true, selinuxfs = true, squashfs = true, erofs = true,
	sysfs = true, tracefs = true,
})
-- Seconds given to df: a hanging mount point (dead NFS server) must not block the script
local df_timeout = lunasense.setting("df_timeout", 3)
-- Mount points published at most (7 values each), a safety net on hosts with many mounts
local max_mounts = lunasense.setting("max_mounts", 100)
-- GNU df gives sizes and file nodes in one call; POSIX df (busybox) is the fallback
local df_gnu = lunasense.setting("df_gnu", "df -B1 --output=source,fstype,size,used,avail,itotal,iavail,target")
local df_posix = lunasense.setting("df_posix", "df -P -B1 -T")

local function mount_excluded(mount_point)
	for _, pattern in ipairs(mount_points_exclude) do
		if mount_point:find(pattern) then
			return true
		end
	end
	return false
end

-- /proc/self/mounts escapes spaces, tabs, newlines and backslashes as \ooo
local function unescape(text)
	return (text:gsub("\\(%d%d%d)", function(octal)
		return string.char(tonumber(octal, 8))
	end))
end

local read_only = {}
for line in lunasense.lines(mounts_path) do
	local mount_point, options = line:match("^%S+%s+(%S+)%s+%S+%s+(%S+)")
	if mount_point then
		local ro = false
		for option in options:gmatch("[^,]+") do
			if option == "ro" then
				ro = true
			end
		end
		read_only[unescape(mount_point)] = ro
	end
end

-- Kept between runs: the timeout prefix, empty when the timeout command is missing
if filesystem_timeout_prefix == nil then
	filesystem_timeout_prefix = lunasense.run("command -v timeout") and ("timeout " .. df_timeout .. " ") or ""
end

-- "; true": df fails when one mount point cannot be read, the other lines are still valid
local function df(arguments)
	return lunasense.run("(LC_ALL=C " .. filesystem_timeout_prefix .. arguments .. " 2>/dev/null; true)") or ""
end

local entries = {}
local start = lunasense.time()
local output = df(df_gnu)
if output:match("^[^\n]*IFree") then
	for line in output:gmatch("[^\n]+") do
		local fs_type, size, used, avail, files, files_free, mount_point =
			line:match("^.-%s+(%S+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%S+)%s+(%S+)%s+(/.*)$")
		if fs_type then
			entries[#entries + 1] = {
				fs_type = fs_type, mount_point = mount_point,
				size = tonumber(size), used = tonumber(used), avail = tonumber(avail),
				files = tonumber(files), files_free = tonumber(files_free),
			}
		end
	end
elseif lunasense.time() - start < 1 then
	-- No GNU df (and it did not time out): sizes only
	for line in df(df_posix):gmatch("[^\n]+") do
		local fs_type, size, used, avail, mount_point =
			line:match("^.-%s+(%S+)%s+(%d+)%s+(%d+)%s+(%d+)%s+%S+%s+(/.*)$")
		if fs_type then
			entries[#entries + 1] = {
				fs_type = fs_type, mount_point = mount_point,
				size = tonumber(size), used = tonumber(used), avail = tonumber(avail),
			}
		end
	end
end

local ids = {}
local mounts = 0
for _, entry in ipairs(entries) do
	local mount_point = entry.mount_point
	if mounts < max_mounts and not fs_types_exclude[entry.fs_type] and not mount_excluded(mount_point) then
		mounts = mounts + 1
		-- "/" -> filesystem_root_..., "/var/log" -> filesystem_var_log_...
		-- Field suffixes have no '_': "/a" + suffix can never equal "/a/<x>" + another suffix
		local base = lunasense.id("filesystem", mount_point == "/" and "root" or mount_point:sub(2))
		if ids[base] then
			-- Same id from another mount point ("/a b" and "/a_b") or a mount point listed twice
			local count = 2
			while ids[base .. "_" .. count] do
				count = count + 1
			end
			base = base .. "_" .. count
		end
		ids[base] = true
		local name = "Filesystem " .. mount_point
		lunasense.add{
			id = base .. "_size",
			name = name .. " size",
			value = entry.size,
			unit = "B",
			class = "data_size",
		}
		lunasense.add{
			id = base .. "_free",
			name = name .. " free",
			value = entry.size - entry.used,
			unit = "B",
			class = "data_size",
		}
		lunasense.add{
			id = base .. "_avail",
			name = name .. " available",
			value = entry.avail,
			unit = "B",
			class = "data_size",
		}
		-- Like df: used space of the space usable by unprivileged users
		local usable = entry.used + entry.avail
		lunasense.add{
			id = base .. "_used",
			name = name .. " used",
			value = usable > 0 and lunasense.round(100 * entry.used / usable, 1) or nil,
			unit = "%",
		}
		-- File nodes: btrfs and some others have no fixed number (0 or "-")
		if entry.files and entry.files > 0 then
			lunasense.add{
				id = base .. "_inodes",
				name = name .. " inodes",
				value = entry.files,
			}
			lunasense.add{
				id = base .. "_ifree",
				name = name .. " free inodes",
				value = entry.files_free,
			}
			-- Small disks often run out of inodes before space
			lunasense.add{
				id = base .. "_iused",
				name = name .. " inodes used",
				value = lunasense.round(100 * (entry.files - entry.files_free) / entry.files, 1),
				unit = "%",
			}
		end
		if read_only[mount_point] ~= nil then
			lunasense.add{
				id = base .. "_readonly",
				name = name .. " read-only",
				value = read_only[mount_point],
			}
		end
	end
end
