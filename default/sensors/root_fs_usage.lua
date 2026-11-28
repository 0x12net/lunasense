local df = io.popen("df -P /")
df:read("l") --header
local usage = string.match(df:read("l") or "", "(%d+)%%")
df:close()
assert(usage, "cannot read df output")

sensor.value = string.format("%.1f", tonumber(usage))
sensor.name = "Root FS usage"
sensor.id = "root_fs_usage"
sensor.unit = "%"
sensor.class = "None"
