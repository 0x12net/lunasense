-- bcache: cache set usage, hit and miss rates, bypassed and dirty data, writeback rate, cache device writes and errors
-- Source: /sys/fs/bcache/<uuid>/{*,stats_total,bdev*,cache*}
-- Settings
local bcache_path = lunasense.setting("bcache_path", "/sys/fs/bcache")

-- bcache sizes are "human readable": "20.4G", "1.1M/sec", "512" (powers of 1024)
local multipliers = { k = 1024, M = 1024 ^ 2, G = 1024 ^ 3, T = 1024 ^ 4, P = 1024 ^ 5, E = 1024 ^ 6 }
local function dehumanize(text)
	if not text then
		return nil
	end
	local number, suffix = text:match("^%s*(%-?[%d.]+)([kMGTPE]?)")
	if not number then
		return nil
	end
	return tonumber(number) * (multipliers[suffix] or 1)
end

-- "key: value" lines of writeback_rate_debug
local function debug_values(path)
	local values = {}
	for line in lunasense.lines(path) do
		local key, value = line:match("^([%w ]+):%s*(%S+)")
		if key then
			values[key] = value
		end
	end
	return values
end

local function add_rate(id, name, counter, unit, class, digits)
	lunasense.add{
		id = id,
		name = name,
		value = lunasense.round(lunasense.rate(id, counter), digits),
		unit = unit,
		class = class,
	}
end

-- Byte counters bcache prints only "human readable" ("512.3G": steps of 0.1 GiB): a rate over
-- 10 s would alternate between 0 and spikes, so they are published as totals.
local function add_total(id, name, bytes)
	lunasense.add{
		id = id,
		name = name,
		value = lunasense.round(bytes),
		unit = "B",
		class = "data_size",
		state_class = "total_increasing",
	}
end

for _, uuid in ipairs(lunasense.list(bcache_path)) do
	local set = bcache_path .. "/" .. uuid
	-- Cache sets are directories named by their UUID (not "register", "pendings_cleanup"...)
	if uuid:find("^%x+%-%x+%-%x+%-%x+%-%x+$") then
		local short = uuid:sub(1, 8)
		local function key(...)
			return lunasense.id("bcache", short, ...)
		end
		local name = "Bcache " .. short
		lunasense.add{
			id = key("cache_available"),
			name = name .. " cache available",
			value = lunasense.number(set .. "/cache_available_percent"),
			unit = "%",
		}
		lunasense.add{
			id = key("root_usage"),
			name = name .. " root node usage",
			value = lunasense.number(set .. "/root_usage_percent"),
			unit = "%",
		}
		lunasense.add{
			id = key("tree_depth"),
			name = name .. " btree depth",
			value = lunasense.number(set .. "/tree_depth"),
		}
		lunasense.add{
			id = key("btree_cache_size"),
			name = name .. " btree cache size",
			value = dehumanize(lunasense.read(set .. "/btree_cache_size")),
			unit = "B",
			class = "data_size",
		}

		for _, entry in ipairs(lunasense.list(set)) do
			local path = set .. "/" .. entry
			if entry:find("^bdev%d+$") then
				-- Backing device: hits, misses and bypassed IO since it was attached
				local stats = path .. "/stats_total/"
				local hits = lunasense.number(stats .. "cache_hits")
				local misses = lunasense.number(stats .. "cache_misses")
				add_rate(key(entry, "hits"), name .. " " .. entry .. " hits", hits, "/s", nil, 1)
				add_rate(key(entry, "misses"), name .. " " .. entry .. " misses", misses, "/s", nil, 1)
				local hits_delta = lunasense.delta(key(entry, "hit_ratio_hits"), hits)
				local misses_delta = lunasense.delta(key(entry, "hit_ratio_misses"), misses)
				lunasense.add{
					id = key(entry, "hit_ratio"),
					name = name .. " " .. entry .. " hit ratio",
					value = hits_delta and misses_delta and hits_delta + misses_delta > 0
						and lunasense.round(100 * hits_delta / (hits_delta + misses_delta), 1) or nil,
					unit = "%",
				}
				add_total(key(entry, "bypassed"), name .. " " .. entry .. " bypassed",
					dehumanize(lunasense.read(stats .. "bypassed")))
				lunasense.add{
					id = key(entry, "dirty_data"),
					name = name .. " " .. entry .. " dirty data",
					value = lunasense.round(dehumanize(lunasense.read(path .. "/dirty_data"))),
					unit = "B",
					class = "data_size",
				}
				local writeback = debug_values(path .. "/writeback_rate_debug")
				lunasense.add{
					id = key(entry, "writeback_rate"),
					name = name .. " " .. entry .. " writeback rate",
					value = lunasense.round(dehumanize(writeback.rate)),
					unit = "B/s",
					class = "data_rate",
				}
			elseif entry:find("^cache%d+$") then
				-- Cache device: data written to the cache, IO errors (decayed count, a gauge)
				add_total(key(entry, "written"), name .. " " .. entry .. " written",
					dehumanize(lunasense.read(path .. "/written")))
				add_total(key(entry, "metadata_written"), name .. " " .. entry .. " metadata written",
					dehumanize(lunasense.read(path .. "/metadata_written")))
				lunasense.add{
					id = key(entry, "io_errors"),
					name = name .. " " .. entry .. " IO errors",
					value = lunasense.number(path .. "/io_errors"),
				}
			end
		end
	end
end
