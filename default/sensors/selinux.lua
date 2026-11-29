-- selinux: whether SELinux is enabled, its current and configured enforcement modes
-- Source: /sys/fs/selinux/enforce, /etc/selinux/config

-- Settings
local selinuxfs_dir = lunasense.setting("selinuxfs_dir", "/sys/fs/selinux")
local config_file = lunasense.setting("config_file", "/etc/selinux/config")

sensor.period = 60

-- SELinux is enabled when selinuxfs is mounted: published OFF otherwise, like node_exporter.
local enforce = lunasense.number(selinuxfs_dir .. "/enforce")
lunasense.add{ id = "selinux_enabled", name = "SELinux enabled", value = enforce ~= nil }
if enforce then
	lunasense.add{ id = "selinux_current_mode", name = "SELinux current mode", value = enforce == 1 and "enforcing" or "permissive" }
	-- SELINUX=enforcing|permissive|disabled, the mode applied at the next boot
	local mode
	for line in lunasense.lines(config_file) do
		mode = line:match("^%s*SELINUX%s*=%s*([%w]+)") or mode
	end
	if mode then
		lunasense.add{ id = "selinux_config_mode", name = "SELinux configured mode", value = mode:lower() }
	end
end
