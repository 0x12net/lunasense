-- entropy: entropy available in the kernel random pool and pool size, in bits
-- Source: /proc/sys/kernel/random/entropy_avail and poolsize
-- Settings
local random_dir = lunasense.setting("random_dir", "/proc/sys/kernel/random")

local available = lunasense.number(random_dir .. "/entropy_avail")
if available then
	lunasense.add{ id = "entropy_available", name = "Entropy available bits", value = available }
end
local pool = lunasense.number(random_dir .. "/poolsize")
if pool then
	lunasense.add{ id = "entropy_pool_size", name = "Entropy pool size bits", value = pool }
end
