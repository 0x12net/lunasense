-- network_route: number of IPv4 and IPv6 unicast routes, interface and gateway of the default routes
-- Source: /proc/net/route (main table), /proc/net/ipv6_route
-- Settings
local route_path = lunasense.setting("route_path", "/proc/net/route")
local ipv6_route_path = lunasense.setting("ipv6_route_path", "/proc/net/ipv6_route")

local RTF_REJECT = 0x0200
local RTF_ANYCAST = 0x00100000
local RTF_LOCAL = 0x80000000

-- IPv4 address from the little endian hexadecimal of /proc/net/route
local function ipv4(hex)
	local value = tonumber(hex, 16)
	return string.format("%d.%d.%d.%d", value & 0xff, (value >> 8) & 0xff, (value >> 16) & 0xff, (value >> 24) & 0xff)
end

-- IPv6 address from 32 hexadecimal digits, shortened (longest run of zero groups as "::")
local function ipv6(hex)
	local groups = {}
	for group in hex:gmatch("%x%x%x%x") do
		groups[#groups + 1] = string.format("%x", tonumber(group, 16))
	end
	local best_start, best_length, start = nil, 1, nil
	for i = 1, 9 do
		if groups[i] == "0" then
			start = start or i
		else
			if start and i - start > best_length then
				best_start, best_length = start, i - start
			end
			start = nil
		end
	end
	if best_start == nil then
		return table.concat(groups, ":")
	end
	local before = table.concat(groups, ":", 1, best_start - 1)
	local after = table.concat(groups, ":", best_start + best_length, 8)
	return before .. "::" .. after
end

-- IPv4: Iface Destination Gateway Flags RefCnt Use Metric Mask MTU Window IRTT
local file = io.open(route_path, "r")
if file then
	local routes = 0
	local default_device, default_gateway, default_metric = "none", "none", nil
	file:read("l")
	for line in file:lines() do
		local device, destination, gateway, flags, metric, mask =
			line:match("^(%S+)%s+(%x+)%s+(%x+)%s+(%x+)%s+%S+%s+%S+%s+(%d+)%s+(%x+)")
		if not device then
			file:close()
			error("unexpected line in " .. route_path .. ": " .. line)
		end
		if tonumber(flags, 16) & RTF_REJECT == 0 then
			routes = routes + 1
			metric = tonumber(metric)
			if tonumber(destination, 16) == 0 and tonumber(mask, 16) == 0 then
				if default_metric == nil or metric < default_metric then
					default_metric = metric
					default_device = device
					default_gateway = tonumber(gateway, 16) == 0 and "none" or ipv4(gateway)
				end
			end
		end
	end
	file:close()
	lunasense.add({ id = "network_route_ipv4_routes", name = "IPv4 routes", value = routes })
	lunasense.add({ id = "network_route_ipv4_default_interface", name = "IPv4 default route interface", value = default_device })
	lunasense.add({ id = "network_route_ipv4_default_gateway", name = "IPv4 default gateway", value = default_gateway })
end

-- IPv6: destination prefix_length source source_length next_hop metric refcnt use flags device
file = io.open(ipv6_route_path, "r")
if file then
	local routes = 0
	local default_device, default_gateway, default_metric = "none", "none", nil
	for line in file:lines() do
		local destination, length, gateway, metric, flags, device =
			line:match("^(%x+)%s+(%x+)%s+%x+%s+%x+%s+(%x+)%s+(%x+)%s+%x+%s+%x+%s+(%x+)%s+(%S+)%s*$")
		if not destination or #destination ~= 32 then
			file:close()
			error("unexpected line in " .. ipv6_route_path .. ": " .. line)
		end
		flags = tonumber(flags, 16)
		-- Unicast routes only, like node_exporter: not unreachable/prohibit, local, anycast or
		-- multicast (ff00::/8). This file has no table column and lists every table: the local
		-- table is excluded by these types, but routes of other policy routing tables (e.g.
		-- Tailscale's 52) are counted too and may give the default route, unlike IPv4 (main only).
		if flags & (RTF_REJECT | RTF_LOCAL | RTF_ANYCAST) == 0 and not destination:find("^ff") then
			routes = routes + 1
			metric = tonumber(metric, 16)
			if tonumber(length, 16) == 0 then
				if default_metric == nil or metric < default_metric then
					default_metric = metric
					default_device = device
					default_gateway = gateway:find("^0+$") and "none" or ipv6(gateway)
				end
			end
		end
	end
	file:close()
	lunasense.add({ id = "network_route_ipv6_routes", name = "IPv6 routes", value = routes })
	lunasense.add({ id = "network_route_ipv6_default_interface", name = "IPv6 default route interface", value = default_device })
	lunasense.add({ id = "network_route_ipv6_default_gateway", name = "IPv6 default gateway", value = default_gateway })
end
