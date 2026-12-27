-- Biome control: geoform decides at which heights each of the game's
-- biomes appears.
--
-- Games and mods give their biomes height limits made for the engine's
-- own terrain, which rarely rises above 100 nodes. On geoform's terrain
-- those limits cut biomes off half way up a hill (Ethereal's desert ends
-- at y 23, its grassland at 71), and whatever biome has the next nearest
-- climate takes over above. Here every biome is given a role, and its
-- height range is rebuilt from that role:
--
--   family    biomes that share a heat/humidity point (grassland,
--             grassland_dunes, grassland_ocean, grassland_under) are one
--             climate with layers stacked by height.
--   main      the family's land layer (the one whose name the others
--             extend, else the widest one above sea level). It reaches up
--             without limit, so the climate decides the biome at any
--             height; geoform's altitude chill does the cooling.
--   highland  layers above the main one (tundra_highland). Their lower
--             limit is scaled by biome_highland_scale to the world's
--             taller relief.
--   alpine    a family whose lowest layer starts well above the sea
--             (Ethereal's mountain): scaled the same way.
--   lowland   a main layer the game keeps within a few nodes of the sea
--             (mangrove, swamp): it keeps a scaled upper limit.
--   band, shore, ocean
--             layers below the main one keep their limits; gaps in the
--             stack are closed, and a lowest layer that reaches under
--             water reaches down without limit.
--   under     cave biomes (deep with no top node, or below sea level and
--             named for caves) are not used for the surface.
--   other     biomes far from sea level (floatlands, Nether, End) are
--             left as they are.
--
-- Rules override the result per biome, in this order (later wins):
-- profiles/<mod>.conf shipped with geoform for mods that are loaded, rules
-- from other mods (geoform.biome_rule), the world's geoform_biomes.conf.
-- A rule can also hand a biome's climate to another biome above a height
-- (name.above), or make a biome the cover of Geoform's mesas instead of a
-- climate biome (mesa_biome).

local B = {}

local FAR = 1000    -- biomes wholly this far from sea level are "other"
local LOW = 10      -- a main layer topping out this close to the sea is lowland
local UNDER = 16    -- a layer with no top node ending this deep is a cave biome
local FIELDS = {y_min = true, y_max = true, heat = true, humidity = true, weight = true}

local function range(d)
	return (d.min_pos and d.min_pos.y) or d.y_min or -31000,
		(d.max_pos and d.max_pos.y) or d.y_max or 31000
end

local function prefix_count(m, members)
	local n, name = 0, m.name
	for _, o in ipairs(members) do
		if o ~= m and o.name:sub(1, #name) == name then n = n + 1 end
	end
	return n
end

-- Rebuild the height ranges. sea: water level; hs: highland scale;
-- rules: name -> {off, y_min, y_max, heat, humidity, weight}.
-- Returns name -> resolved entry.
function B.resolve(sea, hs, rules)
	local out, fams, order = {}, {}, {}
	for name, d in pairs(core.registered_biomes) do
		local y0, y1 = range(d)
		local e = {name = name, y0 = y0, y1 = y1, y_min = y0, y_max = y1,
			heat = d.heat_point or 50, humidity = d.humidity_point or 50}
		if y1 < sea - FAR or y0 > sea + FAR then
			e.role = "other"
		elseif (not d.node_top and y1 < sea - UNDER) or (y1 <= sea and
				not name:lower():find("ocean") and (name:lower():find("under")
				or name:lower():find("cave") or name:lower():find("dark"))) then
			e.role, e.off = "under", true
		else
			local key = e.heat .. "/" .. e.humidity
			if not fams[key] then fams[key] = {}; order[#order + 1] = key end
			table.insert(fams[key], e)
		end
		out[name] = e
	end

	for _, key in ipairs(order) do
		local m = fams[key]
		table.sort(m, function(a, b)
			if a.y0 ~= b.y0 then return a.y0 < b.y0 end
			return a.name < b.name
		end)
		-- the main layer
		local main, best
		for _, e in ipairs(m) do
			local lo, hi = math.max(e.y0, sea + 1), math.min(e.y1, sea + 300)
			local score = prefix_count(e, m) * 1e6 + math.max(hi - lo, -1) * 10 - #e.name * 1e-3
			if not best or score > best then main, best = e, score end
		end
		local mi
		for i, e in ipairs(m) do
			if e == main then mi = i end
			e.family = main.name
			e.role = e.y0 < sea - 5 and "ocean" or e.y1 <= sea + 5 and "shore" or "band"
		end
		main.role = "main"
		-- a family that starts well above the sea is all mountain
		local alpine = m[1].y0 > sea + 5
		for i, e in ipairs(m) do
			if alpine or (i > mi and e.y0 > main.y0) then
				e.role = "highland"
				e.y_min = math.floor(sea + (e.y0 - sea) * hs + 0.5)
			elseif i ~= mi and e.y0 == main.y0 then
				e.role = "main"
			end
		end
		if alpine then main.role = "alpine" end
		table.sort(m, function(a, b)
			if a.y_min ~= b.y_min then return a.y_min < b.y_min end
			return a.name < b.name
		end)
		-- close the stack: each layer reaches up to the next one
		-- (from the top, so layers starting at the same height match)
		for i = #m, 1, -1 do
			local e, nx = m[i], m[i + 1]
			if nx then
				e.y_max = nx.y_min > e.y_min and nx.y_min - 1 or nx.y_max
			elseif e == main and main.y1 - sea <= LOW then
				e.role = "lowland"
				e.y_max = math.floor(sea + (main.y1 - sea) * hs + 0.5)
			else
				e.y_max = 31000
			end
		end
		for _, e in ipairs(m) do
			if e.y0 < sea and e.y0 == m[1].y0 then e.y_min = -31000 end
		end
	end

	-- overrides
	for name, r in pairs(rules or {}) do
		local e = type(r) == "table" and out[name]
		if e then
			if r.off ~= nil then e.off = r.off and true or nil end
			for f in pairs(FIELDS) do
				if r[f] ~= nil then e[f] = r[f]; e.custom = true end
			end
			if r.above ~= nil then e.above = r.above end
		end
	end
	-- the biome of the mesa landform: used on mesas only, not by climate
	local mb = rules and rules.mesa_biome
	if type(mb) == "string" and out[mb] then
		out[mb].role, out[mb].mesa_only, out[mb].custom = "mesa", true, true
	end
	-- "above": another biome takes this one's climate above its y_max
	-- (Ethereal's cold grassland turns to taiga on high ground)
	for name, e in pairs(out) do
		local base = e.above and e.above ~= "" and core.registered_biomes[e.above]
		if base and e.y_max < 31000 and not e.off then
			local v = name .. ">" .. e.above
			out[v] = {name = v, base = e.above, role = "above", family = e.family,
				heat = e.heat, humidity = e.humidity, y_min = e.y_max + 1, y_max = 31000,
				y0 = e.y_max + 1, y1 = 31000, custom = true}
		end
	end
	return out
end

-- Rules from a rules file: "name = off" / "name = on" or
-- "name.field = value" (fields y_min, y_max, heat, humidity, weight, and
-- above = the biome that takes over above y_max), and
-- "mesa_biome = name": the biome of Geoform's mesas.
function B.read_rules(path, rules)
	rules = rules or {}
	local f = io.open(path, "r")
	if not f then return rules end
	f:close()
	local conf = Settings(path)
	for k, v in pairs(conf:to_table()) do
		local name, field = k:match("^(.-)%.([%w_]+)$")
		if name and FIELDS[field] then
			rules[name] = rules[name] or {}
			rules[name][field] = tonumber(v)
		elseif name and field == "above" then
			rules[name] = rules[name] or {}
			rules[name].above = v
		elseif k == "mesa_biome" then
			rules.mesa_biome = v
		elseif v == "off" or v == "on" then
			rules[k] = rules[k] or {}
			rules[k].off = v == "off"
		else
			core.log("warning", ("[geoform] %s: ignored '%s = %s'"):format(path, k, v))
		end
	end
	return rules
end

-- A decoration's height limits, given the biomes it is listed for
-- (resolved entries; empty for all biomes). Limits made for the game's
-- biome ranges follow the new ones: a cap at or above the top of one of
-- its biomes (Ethereal's trees stop at y 100, its desert at 23) goes up
-- with the biome, a floor at or below the bottom of one goes down with
-- it. Other limits well clear of the sea are scaled like highland layers;
-- limits near sea level (reeds, kelp) or far from it (floatlands) are
-- kept.
function B.deco_range(y0, y1, ents, sea, hs)
	local function scale(y) return math.floor(sea + (y - sea) * hs + 0.5) end
	local gtop, gbot, rtop, rbot
	for _, e in ipairs(ents) do
		if not e.off and e.role ~= "under" and e.role ~= "other" then
			gtop = math.min(gtop or 1e9, e.y1)
			gbot = math.max(gbot or -1e9, e.y0)
			rtop = math.max(rtop or -1e9, e.y_max)
			rbot = math.min(rbot or 1e9, e.y_min)
		end
	end
	if y1 > sea + LOW and y1 < sea + FAR then
		if gtop and y1 >= gtop then y1 = math.max(y1, rtop) else y1 = scale(y1) end
	end
	if y0 > sea + LOW and y0 < sea + FAR then
		if gbot and y0 <= gbot then y0 = math.min(y0, rbot) else y0 = scale(y0) end
	end
	return y0, y1
end

-- One line per biome, sorted by family and height.
function B.report(res, filter)
	local list = {}
	for _, e in pairs(res) do
		if not filter or e.name:find(filter, 1, true) then list[#list + 1] = e end
	end
	table.sort(list, function(a, b)
		local fa, fb = a.family or "~" .. a.role, b.family or "~" .. b.role
		if fa ~= fb then return fa < fb end
		if a.y_min ~= b.y_min then return a.y_min < b.y_min end
		return a.name < b.name
	end)
	local lines = {}
	for _, e in ipairs(list) do
		lines[#lines + 1] = ("%-32s %-8s %6d..%-6d (game %d..%d) heat %g humidity %g%s%s")
			:format(e.name, e.role, e.y_min, e.y_max, e.y0, e.y1, e.heat, e.humidity,
				e.off and " OFF" or "", e.custom and " (rule)" or "")
	end
	return lines
end

return B
