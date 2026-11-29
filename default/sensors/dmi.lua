-- dmi: firmware, board, chassis and product information of the machine (DMI/SMBIOS)
-- Source: /sys/class/dmi/id/*

-- Settings
local dmi_dir = lunasense.setting("dmi_dir", "/sys/class/dmi/id")

sensor.period = 3600

-- File, published field, name. Serial numbers and the UUID are readable only by root.
local fields = {
	{ "bios_date", "bios_date", "BIOS date" },
	{ "bios_release", "bios_release", "BIOS release" },
	{ "bios_vendor", "bios_vendor", "BIOS vendor" },
	{ "bios_version", "bios_version", "BIOS version" },
	{ "board_asset_tag", "board_asset_tag", "board asset tag" },
	{ "board_name", "board_name", "board name" },
	{ "board_serial", "board_serial", "board serial" },
	{ "board_vendor", "board_vendor", "board vendor" },
	{ "board_version", "board_version", "board version" },
	{ "chassis_asset_tag", "chassis_asset_tag", "chassis asset tag" },
	{ "chassis_serial", "chassis_serial", "chassis serial" },
	{ "chassis_vendor", "chassis_vendor", "chassis vendor" },
	{ "chassis_version", "chassis_version", "chassis version" },
	{ "product_family", "product_family", "product family" },
	{ "product_name", "product_name", "product name" },
	{ "product_serial", "product_serial", "product serial" },
	{ "product_sku", "product_sku", "product SKU" },
	{ "product_uuid", "product_uuid", "product UUID" },
	{ "product_version", "product_version", "product version" },
	{ "sys_vendor", "system_vendor", "system vendor" },
}

for _, field in ipairs(fields) do
	local value = lunasense.read(dmi_dir .. "/" .. field[1])
	if value then
		value = value:gsub("%s+$", "")
		if value ~= "" then
			lunasense.add{ id = lunasense.id("dmi", field[2]), name = "DMI " .. field[3], value = value }
		end
	end
end
