local file = assert(io.open("/proc/sys/kernel/osrelease", "r"))
local release = file:read("l")
file:close()

sensor.value = release
sensor.name = "Linux kernel"
sensor.id = "linux_kernel"
sensor.class = "None"
