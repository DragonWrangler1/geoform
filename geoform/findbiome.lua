-- geoform/findbiome.lua
-- /geoform_find: the nearest column of a biome, as the mapgen picks it.
--
-- The biome of a column is worked out the way mapgen.lua does it (step 2
-- and the biome choice in the terrain fill): the same chunk-aligned areas
-- of the world grid, the same climate and noise, the same altitude chill
-- and the same nearest heat/humidity point among the biomes allowed at
-- the ground's height. Nothing is generated, so it also finds biomes in
-- places nobody has been yet. Keep the two in step when changing either.

local env = ...
local S, CONF, load_G, unstick = env.S, env.CONF, env.load_G, env.unstick

local floor, abs, max, min, sqrt = math.floor, math.abs, math.max, math.min, math.sqrt
local band = bit.band
local NOWATER = -1e9

local DEFAULT_RADIUS = 4000
local MAX_RADIUS = 30000
local STEP_BUDGET_US = 25000 -- search time per server step
-- how much further to look for gentle dry ground before settling for the
-- nearest column of the biome (an edge of it, often a cliff or a river)
local FALLBACK_EXTRA = 400

-- Biome list (as add_biome in mapgen.lua, climate fields only) ------------

local B -- {id, heat, hum, ymin, ymax, w} per biome, plus B.mesa
local function biome_list()
	if B then return B end
	B = {}
	local function add(id, d, r)
		local e = {
			id = id,
			heat = d.heat_point or 50,
			hum = d.humidity_point or 50,
			ymin = (d.min_pos and d.min_pos.y) or d.y_min or -31000,
			ymax = (d.max_pos and d.max_pos.y) or d.y_max or 31000,
		}
		if r then
			e.heat, e.hum, e.ymin, e.ymax = r.heat, r.humidity, r.y_min, r.y_max
		end
		local w = r and r.weight or d.weight or 1
		e.w = 1 / (w > 0 and w or 1)
		B[#B + 1] = e
		return e
	end
	local RB = geoform.biomes
	for _, d in pairs(core.registered_biomes) do
		local id = core.get_biome_id(d.name)
		local r = RB and RB[d.name]
		if id and not (r and r.off) then
			local e = add(id, d, r)
			if r and r.mesa_only then
				e.ymin, e.ymax = 1e9, -1e9
				B.mesa = e
			end
		end
	end
	for _, r in pairs(RB or {}) do
		local d = r.base and core.registered_biomes[r.base]
		local id = d and core.get_biome_id(r.base)
		if id then add(id, d, r) end
	end
	return B
end

-- The list, for chat: variants (bog_shore, bog_ocean) folded into their
-- biome, as "bog (+ shore, ocean)".
local function compact(names)
	local set, out = {}, {}
	for _, n in ipairs(names) do set[n] = true end
	for _, n in ipairs(names) do
		local base = n:match("^(.*)_(%a+)$")
		if not (base and set[base]) then
			local extra = {}
			for _, v in ipairs({"shore", "ocean", "under", "dunes", "beach"}) do
				if set[n .. "_" .. v] then extra[#extra + 1] = v end
			end
			local short = n:gsub("^geoform:", "")
			out[#out + 1] = #extra > 0 and ("%s (+ %s)"):format(short, table.concat(extra, ", ")) or short
		end
	end
	return table.concat(out, ", ")
end

-- Biomes a column can end up with, by name.
local function findable()
	local names, seen = {}, {}
	for _, e in ipairs(biome_list()) do
		local n = core.get_biome_name(e.id)
		if n and not seen[n] then
			seen[n] = true
			names[#names + 1] = n
		end
	end
	table.sort(names)
	return names
end

-- Per-chunk biome computation ---------------------------------------------

local CHILL = CONF.num("altitude_chill", 0.06)
if S.alpine_snow then CHILL = CONF.num("alpine_chill", 0.24) end
local CLIMATE_LOCAL = CONF.num("climate_local_variation", 0.15)
-- Gentle ground: the slope stays below where the mapgen thins the soil
-- (mapgen.lua, CLIFF), and the relief within OH_R nodes below where it
-- starts to lean the surface into overhangs (OH_S0, as overhang_prepass
-- measures it), with a little margin. Elsewhere the ground the player
-- finds can be some nodes off the column's height.
local GENTLE = CONF.num("cliff_slope", 1.4) * 0.6
local OH_R = CONF.get_bool("overhangs", true) and math.ceil(CONF.num("overhang_depth", 7)) or 0
local BD = OH_R + 1
local OH_RELIEF = 2 * OH_R * 0.6 * 0.9

-- Height range of the bordered columns within OH_R of column bi.
local function relief(H, bi, bx)
	local lo, hi = 1e9, -1e9
	for dz = -OH_R, OH_R do
		local row = bi + dz * bx
		for dx = -OH_R, OH_R do
			local h = H[row + dx]
			if h < lo then lo = h end
			if h > hi then hi = h end
		end
	end
	return hi - lo
end

local function noiseparams(name, fallback)
	return core.get_mapgen_setting_noiseparams(name) or fallback
end
local NP -- heat, humidity and their blend noises, seeded as in mapgen.lua

local CS, CMIN -- chunk size in nodes, and the offset of the chunk grid
local function chunk_grid()
	if CS then return end
	local cs = tonumber(core.get_mapgen_setting("chunksize")) or 5
	CS = cs * 16
	CMIN = -floor((cs - 1) / 2) * 16
end
local function chunk_of(v) return floor((v - CMIN) / CS) end

local maps, H, WS, MM = nil, {}, {}, {}
local hbuf, mbuf, hbbuf, mbbuf, cheat, chum = {}, {}, {}, {}, {}, {}

-- Calls fn(x, z, top, water_level, biome_id, gentle) for each column of
-- chunk (cx, cz) whose biome id is bid (every column if bid is nil);
-- gentle: not steep and no river in it.
local function scan_chunk(G, cx, cz, bid, fn)
	local x0, z0 = cx * CS + CMIN, cz * CS + CMIN
	local sx, sz = CS, CS
	local bx = sx + 2 * BD
	if not maps then
		local size = {x = sx, y = sz, z = 1}
		local function seeded(np)
			local c = table.copy(np)
			c.seed = (c.seed or 0) + G.seed_offset
			return ValueNoiseMap(c, size)
		end
		maps = {seeded(NP.heat), seeded(NP.hum), seeded(NP.heat_b), seeded(NP.hum_b)}
	end
	G.generate_columns(x0 - BD, z0 - BD, bx, sz + 2 * BD, H, WS, MM, NOWATER)
	local p2 = {x = x0, y = z0}
	maps[1]:get_2d_map_flat(p2, hbuf)
	maps[2]:get_2d_map_flat(p2, mbuf)
	maps[3]:get_2d_map_flat(p2, hbbuf)
	maps[4]:get_2d_map_flat(p2, mbbuf)
	if G.has_climate() then
		G.climate(x0, z0, sx, sz, cheat, chum)
		for i = 1, sx * sz do
			hbuf[i] = cheat[i] + (hbuf[i] - 50) * CLIMATE_LOCAL
			mbuf[i] = chum[i] + (mbuf[i] - 50) * CLIMATE_LOCAL
		end
	end
	local list, mesa = biome_list(), B.mesa
	local nb = #list
	local GEO, MRISE = G.GEO, G.MRISE
	local SEA, chill = G.sea, CHILL / G.vscale
	local SURFACE_GEO = bit.bor(G.GEO_CONE, G.GEO_FLOW)
	local ci = 0
	for z = z0, z0 + sz - 1 do
		local brow = (z - z0 + BD) * bx
		for x = x0, x0 + sx - 1 do
			ci = ci + 1
			local bi = brow + (x - x0) + BD + 1
			local top = floor(H[bi])
			local heat = hbuf[ci] + hbbuf[ci]
			local ay = top - SEA - 20
			if MRISE then ay = ay - MRISE[bi] end
			if ay > 0 then
				heat = heat - ay * chill
			elseif top < SEA and band(GEO[bi], 128) ~= 0 then
				heat = heat + (SEA - top) * chill
			end
			local hum = mbuf[ci] + mbbuf[ci]
			local b, bd = list[1], 1e30
			for i = 1, nb do
				local e = list[i]
				if top >= e.ymin and top <= e.ymax then
					local dh, dm = heat - e.heat, hum - e.hum
					local d = (dh * dh + dm * dm) * e.w
					if d < bd then bd = d; b = e end
				end
			end
			if mesa and MRISE and MRISE[bi] > 1 then b = mesa end
			if b and (bid == nil or b.id == bid) then
				local wl = (top < SEA and band(GEO[bi], 128) == 0) and SEA or top
				local ws = WS[bi]
				local river = ws ~= NOWATER and floor(ws) > top
				if river and floor(ws) > wl then wl = floor(ws) end
				local slope = max(abs(H[bi + 1] - H[bi - 1]), abs(H[bi + bx] - H[bi - bx])) * 0.5
				-- (and the biome's own surface: not a moraine, a volcano's
				-- cone or a lava flow, which the mapgen covers with rubble)
				local g = GEO[bi]
				local gentle = slope <= GENTLE and not river
					and band(g, 96) ~= 64 and band(g, SURFACE_GEO) == 0
					and (OH_R == 0 or relief(H, bi, bx) <= OH_RELIEF)
				fn(x, z, top, wl, b.id, gentle)
			end
		end
	end
end

-- Quick test of a chunk against the world grid, before the exact scan:
-- could the biome be there at all? A column's climate lies between the
-- values at the grid points around it, give or take the local noise
-- (HEAT_SLACK), and its ground between their heights give or take the
-- detail the rendering adds (HEIGHT_SLACK). The biome is possible if it is
-- the nearest one somewhere in that box of climate and height.
local HEAT_SLACK = 16   -- local noise: 0.15 of its +-87.5 swing, plus blend
local HEIGHT_SLACK = 40
local HSTEPS = 8

local function may_have(G, cx, cz, target)
	local list = biome_list()
	if target == list.mesa then return true end
	local bs, mo = G.blocksize, G.map_offset
	local X, Z = G.grid_size()
	local x0, z0 = cx * CS + CMIN, cz * CS + CMIN
	local ix0 = max(0, floor((x0 + mo.x) / bs))
	local ix1 = min(X - 1, floor((x0 + CS - 1 + mo.x) / bs) + 1)
	local iz0 = max(0, floor((z0 + mo.z) / bs))
	local iz1 = min(Z - 1, floor((z0 + CS - 1 + mo.z) / bs) + 1)
	local ylo, yhi, tlo, thi, mlo, mhi = 1e9, -1e9, 1e9, -1e9, 1e9, -1e9
	for iz = iz0, iz1 do
		for ix = ix0, ix1 do
			local y, t, m = G.cell_point(ix, iz)
			if not t then return true end -- no climate model: no shortcut
			ylo, yhi = min(ylo, y), max(yhi, y)
			tlo, thi = min(tlo, t), max(thi, t)
			mlo, mhi = min(mlo, m), max(mhi, m)
		end
	end
	ylo, yhi = floor(ylo - HEIGHT_SLACK), floor(yhi + HEIGHT_SLACK)
	ylo, yhi = max(ylo, target.ymin), min(yhi, target.ymax)
	if ylo > yhi then return false end
	tlo, thi = tlo - HEAT_SLACK, thi + HEAT_SLACK
	mlo, mhi = mlo - HEAT_SLACK, mhi + HEAT_SLACK
	local SEA, chill = G.sea, CHILL / G.vscale
	local nb = #list
	local function wins(y, heat, hum)
		local b, bd = nil, 1e30
		for i = 1, nb do
			local e = list[i]
			if y >= e.ymin and y <= e.ymax then
				local dh, dm = heat - e.heat, hum - e.hum
				local d = (dh * dh + dm * dm) * e.w
				if d < bd then bd = d; b = e end
			end
		end
		return b == target
	end
	-- heights: both ends, every biome boundary in between, and steps
	local ys = {ylo, yhi}
	for y = ylo, yhi, 16 do ys[#ys + 1] = y end
	for i = 1, nb do
		local e = list[i]
		for _, v in ipairs({e.ymin - 1, e.ymin, e.ymax, e.ymax + 1}) do
			if v > ylo and v < yhi then ys[#ys + 1] = v end
		end
	end
	for _, y in ipairs(ys) do
		-- the heat range at this height (altitude chill; a closed basin
		-- below sea level may be warmer)
		local ay = y - SEA - 20
		local a, b = tlo, thi
		if ay > 0 then
			a, b = a - ay * chill, b - ay * chill
		elseif y < SEA then
			b = b + (SEA - y) * chill
		end
		-- the target's own climate point, if it is in the box
		local th = min(max(target.heat, a), b)
		local tm = min(max(target.hum, mlo), mhi)
		if wins(y, th, tm) then return true end
		for i = 0, HSTEPS do
			local heat = a + (b - a) * i / HSTEPS
			for j = 0, HSTEPS do
				if wins(y, heat, mlo + (mhi - mlo) * j / HSTEPS) then return true end
			end
		end
	end
	return false
end

local function prepare()
	chunk_grid()
	NP = NP or {
		heat = noiseparams("mg_biome_np_heat",
			{offset = 50, scale = 50, spread = {x = 1000, y = 1000, z = 1000}, seed = 5349, octaves = 3, persistence = 0.5}),
		hum = noiseparams("mg_biome_np_humidity",
			{offset = 50, scale = 50, spread = {x = 1000, y = 1000, z = 1000}, seed = 842, octaves = 3, persistence = 0.5}),
		heat_b = noiseparams("mg_biome_np_heat_blend",
			{offset = 0, scale = 1.5, spread = {x = 8, y = 8, z = 8}, seed = 13, octaves = 2, persistence = 1.0}),
		hum_b = noiseparams("mg_biome_np_humidity_blend",
			{offset = 0, scale = 1.5, spread = {x = 8, y = 8, z = 8}, seed = 90003, octaves = 2, persistence = 1.0}),
	}
end

-- For tests and other mods: the pieces of the search.
geoform.findbiome = {
	prepare = prepare, biome_list = biome_list, scan_chunk = scan_chunk,
	may_have = may_have, chunk_of = chunk_of,
}

-- Search -------------------------------------------------------------------

-- Chunks in square rings around (ccx, ccz), ring by ring.
local function ring_iter(ccx, ccz)
	local r, k, ring = 0, 0, {{0, 0}}
	return function()
		k = k + 1
		while k > #ring do
			r, k, ring = r + 1, 1, {}
			for d = -r, r - 1 do
				ring[#ring + 1] = {d, -r}
				ring[#ring + 1] = {r, d}
				ring[#ring + 1] = {-d, r}
				ring[#ring + 1] = {-r, -d}
			end
		end
		return ccx + ring[k][1], ccz + ring[k][2], r
	end
end

local searches = {} -- player name -> search state

local function finish(name, msg)
	searches[name] = nil
	core.chat_send_player(name, msg)
end

local hud = {} -- player name -> waypoint HUD id

local function show_waypoint(player, label, pos)
	local name = player:get_player_name()
	if hud[name] then player:hud_remove(hud[name]) end
	hud[name] = player:hud_add({
		type = "waypoint",
		name = label,
		text = "m",
		number = 0x9EE06A,
		world_pos = pos,
	})
end

core.register_on_leaveplayer(function(player)
	local name = player:get_player_name()
	hud[name], searches[name] = nil, nil
end)

local function step()
	if not next(searches) then return end
	local G = load_G()
	local t_end = core.get_us_time() + STEP_BUDGET_US
	for name, s in pairs(searches) do
		while core.get_us_time() < t_end do
			local cx, cz, r = s.next()
			-- every column of ring r is at least (r - 1) chunks away
			local reach = max(0, r - 1) * CS
			-- done once nothing closer can turn up: a good spot, or any
			-- spot if no good one is found within FALLBACK_EXTRA beyond it
			if (s.best and reach > s.best_d) or reach > s.radius
					or (not s.best and s.any and reach > s.any_d + FALLBACK_EXTRA) then
				if not s.best then s.best, s.best_d = s.any, s.any_d end
				local p = s.best
				if not p then
					finish(name, ("No %s within %d nodes."):format(s.label, s.radius))
				else
					local player = core.get_player_by_name(name)
					local msg = ("Nearest %s: %d, %d, %d (%d nodes away)."):format(
						s.label, p.x, p.y, p.z, floor(s.best_d + 0.5))
					if player then
						show_waypoint(player, s.label, p)
						if s.tp then
							player:set_pos(p)
							unstick(name, p)
							msg = msg .. " Teleported."
						end
					end
					finish(name, msg)
				end
				break
			end
			local maybe = false
			for _, e in ipairs(s.targets) do
				if may_have(G, cx, cz, e) then maybe = true; break end
			end
			if maybe then
				scan_chunk(G, cx, cz, s.bid, function(x, z, top, wl, _, gentle)
					local dx, dz = x - s.from.x, z - s.from.z
					local d = sqrt(dx * dx + dz * dz)
					if d > s.radius then return end
					local p = {x = x, y = max(top, wl) + 1, z = z}
					if not s.any or d < s.any_d then s.any, s.any_d = p, d end
					if gentle and (wl <= top or s.wet_ok)
							and (not s.best or d < s.best_d) then
						s.best, s.best_d = p, d
					end
				end)
			end
		end
		if core.get_us_time() >= t_end then break end
	end
end

local running = false
local function step_loop()
	step()
	running = next(searches) ~= nil
	if running then core.after(0, step_loop) end
end

local function biome_by_name(param)
	local names = findable()
	-- exact name, with or without the mod prefix (bog for geoform:bog)
	for _, n in ipairs(names) do
		if n == param or n:match(":(.*)$") == param then return n end
	end
	local hits = {}
	for _, n in ipairs(names) do
		if n:find(param, 1, true) then hits[#hits + 1] = n end
	end
	if #hits == 1 then return hits[1] end
	return nil, hits, names
end

core.register_chatcommand("geoform_find", {
	params = "<biome> [radius] [tp]",
	description = "Find the nearest column of a geoform biome (tp: go there, needs teleport)",
	privs = {interact = true},
	func = function(name, param)
		if not geoform.biomes then return false, "Biome control is off in this world." end
		local args = param:split(" ")
		if not args[1] then
			return true, "Biomes: " .. compact(findable())
		end
		if args[1] == "stop" then
			if not searches[name] then return false, "No search running." end
			searches[name] = nil
			return true, "Search stopped."
		end
		local radius, tp = DEFAULT_RADIUS, false
		for i = 2, #args do
			if args[i] == "tp" then
				tp = true
			elseif tonumber(args[i]) then
				radius = min(MAX_RADIUS, max(1, floor(tonumber(args[i]))))
			else
				return false, "Unknown option: " .. args[i]
			end
		end
		if tp and not core.check_player_privs(name, {teleport = true}) then
			return false, "Teleporting needs the teleport privilege."
		end
		local player = core.get_player_by_name(name)
		if not player then return false, "Only players in game can search." end
		local bname, hits, names = biome_by_name(args[1])
		if not bname then
			if #hits > 1 then
				return false, "Which one? " .. table.concat(hits, ", ")
			end
			return false, "No biome called " .. args[1] .. ". Biomes: " .. compact(names)
		end
		prepare()
		local bid = core.get_biome_id(bname)
		local targets = {}
		-- a biome that is all under the sea is found under water
		local wet_ok = true
		for _, e in ipairs(biome_list()) do
			if e.id == bid then
				targets[#targets + 1] = e
				if e.ymax >= geoform.grid().sea then wet_ok = false end
			end
		end
		local from = vector.round(player:get_pos())
		searches[name] = {
			label = bname, bid = bid, targets = targets, from = from,
			radius = radius, tp = tp, wet_ok = wet_ok,
			next = ring_iter(chunk_of(from.x), chunk_of(from.z)),
		}
		if not running then
			running = true
			core.after(0, step_loop)
		end
		return true, ("Searching for %s within %d nodes..."):format(bname, radius)
	end,
})
