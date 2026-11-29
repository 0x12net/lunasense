-- netstat: IP, ICMP, TCP and UDP protocol counters per second (node_exporter default field selection)
-- Source: /proc/net/netstat, /proc/net/snmp, /proc/net/snmp6
-- Settings
local netstat_path = lunasense.setting("netstat_path", "/proc/net/netstat")
local snmp_path = lunasense.setting("snmp_path", "/proc/net/snmp")
local snmp6_path = lunasense.setting("snmp6_path", "/proc/net/snmp6")

-- node_exporter default --collector.netstat.fields:
-- ^(.*_(InErrors|InErrs)|Ip_Forwarding|Ip(6|Ext)_(InOctets|OutOctets)|Icmp6?_(InMsgs|OutMsgs)|
--   TcpExt_(Listen.*|Syncookies.*|TCPSynRetrans|TCPTimeouts|TCPOFOQueue|TCPRcvQDrop)|
--   Tcp_(ActiveOpens|InSegs|OutSegs|OutRsts|PassiveOpens|RetransSegs|CurrEstab)|
--   Udp6?_(InDatagrams|OutDatagrams|NoPorts|RcvbufErrors|SndbufErrors))$
local fields = {
	Ip_Forwarding = true,
	Ip6_InOctets = true,
	Ip6_OutOctets = true,
	IpExt_InOctets = true,
	IpExt_OutOctets = true,
	Icmp_InMsgs = true,
	Icmp_OutMsgs = true,
	Icmp6_InMsgs = true,
	Icmp6_OutMsgs = true,
	TcpExt_TCPSynRetrans = true,
	TcpExt_TCPTimeouts = true,
	TcpExt_TCPOFOQueue = true,
	TcpExt_TCPRcvQDrop = true,
	Tcp_ActiveOpens = true,
	Tcp_InSegs = true,
	Tcp_OutSegs = true,
	Tcp_OutRsts = true,
	Tcp_PassiveOpens = true,
	Tcp_RetransSegs = true,
	Tcp_CurrEstab = true,
}
for _, udp in ipairs({ "Udp", "Udp6" }) do
	for _, field in ipairs({ "InDatagrams", "OutDatagrams", "NoPorts", "RcvbufErrors", "SndbufErrors" }) do
		fields[udp .. "_" .. field] = true
	end
end

-- Protocols node_exporter reads in each file
local protocols = {
	TcpExt = true,
	IpExt = true,
	Ip = true,
	Icmp = true,
	IcmpMsg = true,
	Tcp = true,
	Udp = true,
	UdpLite = true,
	Ip6 = true,
	Icmp6 = true,
	Udp6 = true,
	UdpLite6 = true,
}

local function wanted(protocol, field)
	if field == "InErrors" or field == "InErrs" then
		return true
	end
	if protocol == "TcpExt" and (field:find("^Listen") or field:find("^Syncookies")) then
		return true
	end
	return fields[protocol .. "_" .. field] == true
end

local function publish(protocol, field, value)
	if not protocols[protocol] or not wanted(protocol, field) then
		return
	end
	local key = protocol .. "_" .. field
	local id = lunasense.id("netstat", key)
	if key == "Ip_Forwarding" then
		-- 1: forwarding, 2: not forwarding
		lunasense.add({ id = id, name = "IP forwarding", value = value == 1 })
	elseif key == "Tcp_CurrEstab" then
		lunasense.add({ id = id, name = "Netstat Tcp CurrEstab", value = value })
	elseif field:find("Octets$") then
		lunasense.add({
			id = id,
			name = "Netstat " .. protocol .. " " .. field,
			value = lunasense.round(lunasense.rate(key, value), 2),
			unit = "B/s",
			class = "data_rate",
		})
	else
		lunasense.add({
			id = id,
			name = "Netstat " .. protocol .. " " .. field,
			value = lunasense.round(lunasense.rate(key, value), 2),
			unit = "/s",
		})
	end
end

-- netstat and snmp: pairs of lines "Proto: names..." and "Proto: values..."
for _, path in ipairs({ netstat_path, snmp_path }) do
	local names
	for line in lunasense.lines(path) do
		local protocol, rest = line:match("^(%w+):(.*)$")
		if not protocol then
			error("unexpected line in " .. path .. ": " .. line)
		end
		if names == nil then
			names = { protocol = protocol }
			for name in rest:gmatch("%S+") do
				names[#names + 1] = name
			end
		else
			if names.protocol ~= protocol then
				error("unexpected line in " .. path .. ": " .. line)
			end
			local index = 0
			for word in rest:gmatch("%S+") do
				index = index + 1
				local value = tonumber(word)
				if value == nil or names[index] == nil then
					error("unexpected line in " .. path .. ": " .. line)
				end
				publish(protocol, names[index], value)
			end
			names = nil
		end
	end
end

-- snmp6: lines "Ip6InReceives 1871"
for line in lunasense.lines(snmp6_path) do
	local name, value = line:match("^(%S+)%s+(%d+)%s*$")
	if not name then
		error("unexpected line in " .. snmp6_path .. ": " .. line)
	end
	local protocol, field = name:match("^(UdpLite6)(.+)$")
	if not protocol then
		protocol, field = name:match("^(%a+6)(.+)$")
	end
	if protocol then
		publish(protocol, field, tonumber(value))
	end
end
