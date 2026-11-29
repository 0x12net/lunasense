-- kernel_hung: number of hung tasks detected by the kernel since the boot
-- Source: /proc/sys/kernel/hung_task_detect_count
-- Settings
local count_path = lunasense.setting("count_path", "/proc/sys/kernel/hung_task_detect_count")

-- Present only with CONFIG_DETECT_HUNG_TASK. The count grows rarely: a rate
-- would almost always be 0, the count itself shows when it changes.
local count = lunasense.number(count_path)
if count then
	lunasense.add{
		id = "kernel_hung_tasks",
		name = "Hung tasks detected",
		value = count,
		state_class = "total_increasing",
	}
end
