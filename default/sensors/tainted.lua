-- tainted: kernel taint mask, its flags and whether the kernel is tainted
-- Source: /proc/sys/kernel/tainted
-- Settings
local tainted_path = lunasense.setting("tainted_path", "/proc/sys/kernel/tainted")

sensor.period = 60

-- Bits of the mask (Documentation/admin-guide/tainted-kernels.rst): letter and description
local flags = {
	[0] = { "P", "proprietary module" },
	[1] = { "F", "module force loaded" },
	[2] = { "S", "out of specification system" },
	[3] = { "R", "module force unloaded" },
	[4] = { "M", "machine check" },
	[5] = { "B", "bad page" },
	[6] = { "U", "taint requested by user" },
	[7] = { "D", "kernel died recently" },
	[8] = { "A", "ACPI table overridden" },
	[9] = { "W", "kernel warning" },
	[10] = { "C", "staging driver" },
	[11] = { "I", "firmware workaround" },
	[12] = { "O", "out of tree module" },
	[13] = { "E", "unsigned module" },
	[14] = { "L", "soft lockup" },
	[15] = { "K", "kernel live patched" },
	[16] = { "X", "auxiliary taint" },
	[17] = { "T", "struct randomization" },
	[18] = { "N", "in kernel test" },
	[19] = { "J", "fwctl debug operation" },
}

local content = lunasense.read(tainted_path)
if content then
	local mask = tonumber(content)
	if not mask or mask < 0 or mask ~= math.floor(mask) then
		error("unexpected format of " .. tainted_path .. ": " .. content)
	end
	mask = math.tointeger(mask)
	local letters, descriptions = {}, {}
	for bit = 0, 62 do
		if mask & (1 << bit) ~= 0 then
			local flag = flags[bit] or { "?", "bit " .. bit }
			letters[#letters + 1] = flag[1]
			descriptions[#descriptions + 1] = flag[2]
		end
	end
	lunasense.add{ id = "tainted", name = "Kernel tainted", value = mask ~= 0 }
	lunasense.add{ id = "tainted_mask", name = "Kernel taint mask", value = mask, state_class = "none" }
	lunasense.add{ id = "tainted_flags", name = "Kernel taint flags", value = #letters > 0 and table.concat(letters) or "none" }
	lunasense.add{
		id = "tainted_reasons",
		name = "Kernel taint reasons",
		value = #descriptions > 0 and (table.concat(descriptions, ", "):sub(1, 255)) or "none",
	}
end
