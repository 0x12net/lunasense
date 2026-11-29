-- xfrm: IPsec (XFRM) error counters per second
-- Source: /proc/net/xfrm_stat
-- Settings
local xfrm_path = lunasense.setting("xfrm_path", "/proc/net/xfrm_stat")

for line in lunasense.lines(xfrm_path) do
	local field, value = line:match("^Xfrm(%w+)%s+(%d+)%s*$")
	if not field then
		error("unexpected line in " .. xfrm_path .. ": " .. line)
	end
	-- "InStateProtoError" -> "in_state_proto_error", "in state proto error"
	local snake = field:gsub("(%l)(%u)", "%1_%2"):lower()
	local words = field:gsub("(%l)(%u)", "%1 %2"):lower()
	lunasense.add({
		id = lunasense.id("xfrm", snake),
		name = "XFRM " .. words,
		value = lunasense.round(lunasense.rate(field, tonumber(value)), 2),
		unit = "/s",
	})
end
