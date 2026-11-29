-- filefd: number of allocated file handles and the maximum
-- Source: /proc/sys/fs/file-nr
-- Settings
local file_nr_path = lunasense.setting("file_nr_path", "/proc/sys/fs/file-nr")

-- "allocated  unused(always 0)  maximum"
local content = lunasense.read(file_nr_path)
if content then
	local allocated, maximum = content:match("^(%d+)%s+%d+%s+(%d+)$")
	if not allocated then
		error("unexpected format of " .. file_nr_path .. ": " .. content)
	end
	lunasense.add{ id = "filefd_allocated", name = "File handles allocated", value = tonumber(allocated) }
	lunasense.add{ id = "filefd_maximum", name = "File handles maximum", value = tonumber(maximum) }
end
