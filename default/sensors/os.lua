-- os: operating system name, version and support end from os-release
-- Source: /etc/os-release, /usr/lib/os-release

-- Settings
local os_release_files = lunasense.setting("os_release_files", { "/etc/os-release", "/usr/lib/os-release" })

sensor.period = 3600

-- Field, id, name: the labels of node_exporter's node_os_info.
local fields = {
	{ "NAME", "name", "name" },
	{ "PRETTY_NAME", "pretty_name", "pretty name" },
	{ "ID", "id", "id" },
	{ "ID_LIKE", "id_like", "id like" },
	{ "VERSION", "version", "version" },
	{ "VERSION_ID", "version_id", "version id" },
	{ "VERSION_CODENAME", "version_codename", "version codename" },
	{ "BUILD_ID", "build_id", "build id" },
	{ "VARIANT", "variant", "variant" },
	{ "VARIANT_ID", "variant_id", "variant id" },
	{ "IMAGE_ID", "image_id", "image id" },
	{ "IMAGE_VERSION", "image_version", "image version" },
}

-- Shell-like assignments: KEY=value, KEY="value with \"escapes\"", KEY='value'
local release
for _, file in ipairs(os_release_files) do
	local content = lunasense.read(file)
	if content then
		release = {}
		for line in (content .. "\n"):gmatch("([^\n]*)\n") do
			local key, value = line:match("^%s*([%w_]+)=(.*)$")
			if key then
				value = value:gsub("%s+$", "")
				local quote = value:sub(1, 1)
				if (quote == '"' or quote == "'") and value:sub(-1) == quote and #value >= 2 then
					value = value:sub(2, -2)
					if quote == '"' then
						value = value:gsub("\\(.)", "%1")
					end
				end
				release[key] = value
			end
		end
		break
	end
end

if release then
	for _, field in ipairs(fields) do
		local value = release[field[1]]
		if value and value ~= "" then
			lunasense.add{ id = lunasense.id("os", field[2]), name = "OS " .. field[3], value = value }
		end
	end
	-- The major.minor part of VERSION_ID as a number: "22.04.3" -> 22.04
	local version = tonumber((release.VERSION_ID or ""):match("^%d+%.?%d*") or "")
	if version and version > 0 then
		lunasense.add{ id = "os_version_number", name = "OS version number", value = version }
	end
	-- SUPPORT_END=2025-12-31: end of the support of the release
	local year, month, day = (release.SUPPORT_END or ""):match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
	if year then
		lunasense.add{
			id = "os_support_end",
			name = "OS support end",
			value = string.format("%s-%s-%sT00:00:00+00:00", year, month, day),
			class = "timestamp",
		}
	end
end
