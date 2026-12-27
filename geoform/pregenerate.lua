-- geoform/pregenerate.lua
-- Builds the world grid: plate tectonics sets up crust and uplift, then the
-- landscape evolves over geological time under uplift, river incision
-- (stream power law), hillslope diffusion and isostasy (from mapgen_rivers'
-- terrainlib). Results are written to the world folder.

local modpath = geoform.modpath
local CONF = dofile(modpath .. "/conf.lua")
TERRAINLIB_PATH = modpath .. "/terrainlib_lua/"
local EvolutionModel = dofile(modpath .. "/terrainlib_lua/erosion.lua")
local twist = dofile(modpath .. "/terrainlib_lua/twist.lua")
local tectonics = dofile(modpath .. "/tectonics.lua")
local climate = dofile(modpath .. "/climate.lua")
local post = dofile(modpath .. "/postprocess.lua")

local S = geoform.settings

local function smoothstep(a, b, x)
	local t = (x - a) / (b - a)
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	return t * t * (3 - 2 * t)
end

local function log(msg)
	core.log("action", "[geoform] " .. msg)
end

-- one-character strings for every byte value (packing without string.char
-- calls per cell)
local BYTE = {}
for v = 0, 255 do BYTE[v] = string.char(v) end

local function pack(data, bytes, signed)
	-- Big-endian fixed-width integers, one string.
	local floor = math.floor
	local parts, np, n = {}, 0, #data
	local lim = 256 ^ bytes
	local h = lim / 2
	local chunk, c = {}, 0
	for i = 1, n do
		local v = floor(data[i] + 0.5)
		if signed then
			if v >= h then v = h - 1 elseif v < -h then v = -h end
			if v < 0 then v = v + lim end
		else
			if v < 0 then v = 0 elseif v >= lim then v = lim - 1 end
		end
		if bytes == 1 then
			c = c + 1; chunk[c] = BYTE[v]
		elseif bytes == 2 then
			local hi = floor(v / 256)
			chunk[c + 1] = BYTE[hi]; chunk[c + 2] = BYTE[v - hi * 256]
			c = c + 2
		else
			chunk[c + 1] = BYTE[floor(v / 16777216) % 256]
			chunk[c + 2] = BYTE[floor(v / 65536) % 256]
			chunk[c + 3] = BYTE[floor(v / 256) % 256]
			chunk[c + 4] = BYTE[v % 256]
			c = c + 4
		end
		if c >= 8192 then
			np = np + 1
			parts[np] = table.concat(chunk, "", 1, c)
			c = 0
		end
	end
	np = np + 1
	parts[np] = table.concat(chunk, "", 1, c)
	return table.concat(parts)
end

local function pregenerate()
	local X, Y = S.grid_x, S.grid_z
	local seed = tonumber(core.get_mapgen_setting("seed")) or 0
	local seed32 = math.floor(seed % 2147483647)
	-- timeline worlds: the planet seeds everything, the world seed is the age
	if S.noise_seed then seed32 = S.noise_seed end
	math.randomseed(seed32)
	local t0 = core.get_us_time()

	log(("Pregenerating %dx%d grid (%d nodes per cell, %.1f km wide)"):format(
		X, Y, S.blocksize, X * S.blocksize / 1000))

	local tec = tectonics.generate({
		seed = seed32, X = X, Y = Y, cell = S.blocksize, vscale = S.vscale,
		nplates = S.plates, relief_scale = S.relief_scale, continental = S.continental_fraction,
		hotspots = S.hotspots, plains = S.plains, relict_hills = S.relict_hills,
		layout = S.continent_layout, continents = S.continents, islands = S.islands,
		age = S.age,
		cycle = (S.cycle_length or 0) / 1000,
		log = function(m) log("tectonics: " .. m) end,
	})
	local base, static, active, old = tec.base, tec.static, tec.active, tec.old
	local intra, relict, plain, relict_m = tec.intra, tec.relict, tec.plain, tec.relict_m
	log(("tectonics done in %.1f s"):format((core.get_us_time() - t0) / 1e6))

	-- Small-scale roughness that the rivers organise into drainage networks.
	local function rough_map(sd)
		return ValueNoiseMap({
			offset = 0, scale = 1, seed = sd,
			spread = {x = 160, y = 160, z = 160}, octaves = 6, persistence = 0.55,
			lacunarity = 2, flags = "eased",
		}, {x = X, y = Y, z = 1}):get_2d_map_flat({x = 0, y = 0})
	end
	local rough
	if tec.rework then
		-- roughness moves with the continents, reworked after each rift
		local rw = tec.rework
		local rn = rough_map(seed32 + 41 + rw.seed_new)
		local ro = rw.w < 1 and rough_map(seed32 + 41 + rw.seed_old)
		rough = {}
		for i = 1, X * Y do
			local v = rn[rw.FI[i]]
			if ro then v = (1 - rw.w) * ro[rw.FIP[i]] + rw.w * v end
			rough[i] = v
		end
	else
		rough = rough_map(seed32 + 41)
	end

	local N = X * Y
	-- Tectonic history: active boundaries ramp up through the simulation;
	-- ancient orogens rise early and are then abandoned to erosion.
	local function active_f(t) return 0.15 + 0.85 * t end
	local function old_f(t)
		if t < 0.3 then return t / 0.3 end
		return 1 - 0.75 * (t - 0.3) / 0.7
	end
	local function reference(t, out)
		local a, o = active_f(t), old_f(t)
		for i = 1, N do
			out[i] = base[i] + static[i] + relict[i] + (active[i] + intra[i]) * a + old[i] * o
		end
		return out
	end

	local ref = reference(0, {X = X, Y = Y})
	local dem = {X = X, Y = Y}
	local ramp = 30 * S.vscale
	for i = 1, N do
		-- roughness is stronger on land than on the sea floor
		local land = ref[i] > 0 and 1 or 0.3
		-- plains are smooth; worn hill country is a little smoother
		land = land * (1 - 0.85 * plain[i]) * (1 - 0.3 * relict_m[i])
		-- (roughness moves with the drifting continents)
		dem[i] = ref[i] + rough[i] * ramp * land
	end

	local model = EvolutionModel({
		K = S.erosion_K, m = S.erosion_m, d = S.diffusion,
		compensation_radius = S.compensation_radius,
		sea_level = S.sea_level,
		ocean_outlet = S.fast_pregen,
		coarse_isostasy = S.fast_pregen,
	})
	model.dem = dem
	model:define_isostasy(ref)

	-- Climate: rainfall weights river flow (and so erosion) at every step.
	local cp
	if S.climate then
		local wind = S.wind_direction
		if wind < 0 then wind = math.random() * 360 end
		-- (westerlies: always from the west; the random draw above is
		-- still made, so the random numbers used later stay the same)
		if S.westerlies then wind = 270 end
		cp = {
			wind_from = wind, cell = S.blocksize, seed = seed32,
			inland_loss = 0.12, sea_recovery = 0.7, orographic = 0.004 / S.vscale,
			lee_drying = 300 * S.vscale, min_rain = 0.08, land_recycling = 0.08,
			heat_mean = S.heat_mean, heat_gradient = S.heat_gradient, heat_variation = 16,
			polar = S.polar_climate,
			westerlies = S.westerlies, secondary_rain = 0.7, polar_rain = 0.6,
		}
		log(("climate: prevailing wind from %d degrees%s"):format(math.floor(wind + 0.5),
			S.westerlies and ", with moisture from the south-west (north) and north-west (south),"
			.. " and from the polar seas towards the poles" or ""))
	end
	local function update_rain()
		if cp then model.rain = climate.rain(model.dem, S.sea_level, cp, model.rain) end
	end

	-- Extra, local smoothing (diffusion) on plains and worn hill country,
	-- land only: flattens plains and rounds old hills.
	local sw = {}
	for i = 1, N do sw[i] = 0.45 * plain[i] + 0.3 * relict_m[i] end
	do
		local np, nr, nl = 0, 0, 0
		for i = 1, N do
			if ref[i] > 0 then
				nl = nl + 1
				if plain[i] > 0.5 then np = np + 1 end
				if relict_m[i] > 0.5 then nr = nr + 1 end
			end
		end
		if CONF.get_bool("debug_masks", false) then
			local best, bi = -1, 1
			for y = 50, Y - 51, 10 do for x = 50, X - 51, 10 do
				local sum = 0
				for yy = y - 30, y + 30, 6 do for xx = x - 30, x + 30, 6 do
					local i = yy * X + xx + 1
					if ref[i] > 0 then sum = sum + relict_m[i] end
				end end
				if sum > best then best, bi = sum, y * X + x + 1 end
			end end
			local bx, by = (bi - 1) % X, math.floor((bi - 1) / X)
			log(("debug: hill country centre at world %d,%d"):format(
				bx * S.blocksize - S.blocksize * X / 2, by * S.blocksize - S.blocksize * Y / 2))
		end
		log(("plains %.0f%% of land, old hill country %.0f%%"):format(
			100 * np / math.max(nl, 1), 100 * nr / math.max(nl, 1)))
	end
	local tmp = {}
	for i = 1, N do tmp[i] = 0 end -- (a plain array, not a hash)
	local sea = S.sea_level
	-- (only the cells with a smoothing weight, listed once: the rest of
	-- the map is copied unchanged)
	local slist, ns = {}, 0
	for y = 1, Y - 2 do
		local r = y * X
		for x = 1, X - 2 do
			local i = r + x + 1
			if sw[i] > 0 then ns = ns + 1; slist[ns] = i end
		end
	end
	local function smooth_local(passes)
		for _ = 1, passes do
			for n = 1, ns do
				local i = slist[n]
				local h = dem[i]
				if h > sea then
					local a = (dem[i - 1] + dem[i + 1] + dem[i - X] + dem[i + X]) * 0.25
					if a > sea then h = h + sw[i] * (a - h) end
				end
				tmp[i] = h
			end
			for n = 1, ns do
				local i = slist[n]
				dem[i] = tmp[i]
			end
		end
	end

	local niter = math.max(1, math.ceil(S.evol_time / S.evol_time_step))
	local dt = S.evol_time / niter
	local ref_new = {X = X, Y = Y}
	for it = 1, niter do
		local t1 = core.get_us_time()
		model:diffuse(dt)
		smooth_local(3)
		update_rain()
		model:flow()
		model:erode(dt)
		if it < niter then
			-- Apply this step's tectonic uplift, then let isostasy pull the
			-- large-scale shape toward the new reference.
			reference(it / niter, ref_new)
			local iref = model.isostasy_ref
			for i = 1, N do
				dem[i] = dem[i] + (ref_new[i] - iref[i])
				iref[i] = ref_new[i]
			end
			model:isostasy()
		end
		log(("evolution step %d/%d (%.1f s)"):format(it, niter, (core.get_us_time() - t1) / 1e6))
	end
	-- Young volcanoes sit on top of the eroded landscape; rivers are
	-- routed around them by the final flow pass.
	local young = tec.young
	for i = 1, N do dem[i] = dem[i] + young[i] end
	-- Sea-level biome heat (it does not depend on the terrain): sets the
	-- snowline for glacial erosion and the crags.
	local heat0
	if cp then heat0 = climate.biome_maps(dem, model.rain, S.sea_level, cp) end
	local chill = (tonumber(CONF.get("altitude_chill")) or 0.06) / S.vscale
	if S.glacial_erosion and heat0 then
		log(("glacial erosion: %d cells above the snowline worn down"):format(
			post.glacial_buzzsaw(dem, heat0, N, S.sea_level, chill, S.vscale)))
	end
	if S.landslides then
		log(("landslides: %d cells over the threshold slope"):format(
			post.landslides(dem, X, Y, S.sea_level, 1.2, S.blocksize)))
	end
	-- Tall peaks only among tall ground.
	if S.peak_cap then
		-- with a height limit, the grid's summits stay below it by the
		-- room the crags need (they are added on top in the mapgen)
		local o
		if (S.max_height or 0) > 0 then
			o = {top = S.max_height - 70 * (S.crags or 0) * S.vscale}
			-- with glacial erosion doing the work, only the last stretch
			-- below the limit is squeezed
			if S.glacial_erosion then o.ceil_soft = 60 end
		end
		log(("peak cap: %d cells lowered"):format(post.peak_cap(dem, X, Y, S.sea_level, S.vscale, o)))
	end
	if (S.max_depth or 0) > 0 then
		if S.ocean_compress then
			log(("sea floor: %d cells fitted into %d nodes"):format(
				post.ocean_compress(dem, N, S.sea_level, S.max_depth + S.sea_level), S.max_depth))
		else
			log(("sea floor: %d cells raised"):format(post.depth_floor(dem, N, -S.max_depth)))
		end
	end
	update_rain()
	model:flow()
	-- Lakes over time: outlets cut down, deltas fill them in.
	if S.lake_sediment then
		local nc, nf = post.lake_sediment(model, 0.25, 0.05, 30 * S.vscale, S.sea_level)
		log(("lakes: %d cut down or partly filled by deltas, %d filled in"):format(nc, nf))
		model:flow()
	end
	-- Very large lakes are partly drained (their outlet cut down).
	if S.lake_max_area > 0 then
		local amax = math.max(50, math.floor(S.lake_max_area * 1e6 / (S.blocksize * S.blocksize)))
		for pass = 1, 8 do
			local n = post.shrink_lakes(model, amax, 30 * S.vscale, S.sea_level)
			log(("lakes: %d over %.1f km2 lowered (pass %d)"):format(n, S.lake_max_area, pass))
			if n == 0 then break end
			model:flow()
		end
	end
	-- Large rivers end in estuaries (recorded: a delta may fill one in).
	local estuary_cells = {}
	if S.estuaries then
		local fmin = math.floor(2.5e6 / (S.blocksize * S.blocksize))
		log(("%d estuaries"):format(post.estuaries(model, S.sea_level, fmin, {record = estuary_cells})))
		model:flow()
	end
	-- Fewer, larger rivers reach the sea.
	if S.coastal_river_min > 0 then
		local fmin = S.coastal_river_min / (S.blocksize * S.blocksize)
		log(("%d small coastal streams removed"):format(post.coastal_creeks(model, S.sea_level, fmin)))
	end

	-- Lakes in dry country keep only what their rivers bring: they shrink
	-- to salt lakes or dry out (evaporation grows with the heat). Closed
	-- basins below sea level then stay dry land, or hold their own lake.
	if S.basins and cp and heat0 then
		local sea = S.sea_level
		local mdem = model.dem
		local E = S.lake_evaporation
		-- (the biome lapse rate, as in the mapgen)
		local bchill = S.alpine_snow and (tonumber(CONF.get("alpine_chill"))
			or 0.24) / S.vscale or chill
		local function evap(c)
			local h = heat0[c] - math.max(mdem[c] - sea, 0) * bchill
			return E * (0.4 + 1.2 * smoothstep(10, 80, h))
		end
		local ns, nd = post.terminal_lakes(model, sea, evap, 12)
		log(("lakes: %d shrunk to salt lakes, %d dried out"):format(ns, nd))
	end
	if S.basins then
		log(("closed basins below sea level: %d cells"):format(
			post.inland_basins(model, tec.geo, S.sea_level, 128, 20)))
	end

	-- Canyons: a few large upland rivers have cut a canyon back into the
	-- land. At its head (the knickpoint) the river falls in one waterfall;
	-- below, the canyon floor is lowered by a depth that fades out
	-- downstream. Stored per cell (nodes, 0 = none); the mapgen carves it.
	local canyon = {}
	for i = 1, N do canyon[i] = 0 end
	if S.canyons > 0 then
		local dirs, flow, mdem, mlakes = model.dirs, model.rivers, model.dem, model.lakes
		local sea = S.sea_level
		local VS = S.vscale
		local minflow = 3600 * 30 / (S.blocksize * S.blocksize) -- ~ a 5+ node wide river
		local cand = {}
		for i = 1, N do
			local h = mdem[i]
			if flow[i] >= minflow and h - sea >= 45 * VS and mlakes[i] <= h + 0.5 then
				cand[#cand + 1] = i
			end
		end
		local rng = PcgRandom(seed32 + 4242)
		for k = #cand, 2, -1 do
			local r = rng:next(1, k)
			cand[k], cand[r] = cand[r], cand[k]
		end
		local spacing = math.floor(1800 / S.blocksize)
		local taken = {}
		local placed = 0
		local maxn = math.floor(N * S.blocksize * S.blocksize / 4e7 * S.canyons + 0.5)
		local DX = {0, 1, 0, -1}
		local DY = {1, 0, -1, 0}
		for _, i in ipairs(cand) do
			if placed >= maxn then break end
			local x, y = (i - 1) % X, math.floor((i - 1) / X)
			local free = true
			for _, t in ipairs(taken) do
				if math.abs(t[1] - x) < spacing and math.abs(t[2] - y) < spacing then free = false; break end
			end
			if free then
				local h0 = mdem[i]
				local C = math.min((22 + rng:next(0, 40)) * VS, (h0 - sea) * 0.6)
				local len = math.floor((280 + rng:next(0, 420)) / S.blocksize + 0.5)
				local j, ok = i, 0
				local path = {}
				local joinF -- floor of another canyon this one runs into
				for k = 0, len do
					if canyon[j] > 0 then
						joinF = math.max(math.floor(mdem[j] + 0.5), math.floor(mlakes[j] + 0.5)) - canyon[j]
						break
					end
					local d = C * (1 - k / (len + 1))
					local h = mdem[j]
					if mlakes[j] > h + 0.5 or h - d < sea + 4 then break end
					path[#path + 1] = {j, d}
					local dir = dirs[j]
					if dir < 1 or dir > 4 then break end
					local jx, jy = (j - 1) % X + DX[dir], math.floor((j - 1) / X) + DY[dir]
					if jx < 0 or jy < 0 or jx >= X or jy >= Y then break end
					j = jy * X + jx + 1
					ok = k
				end
				if #path >= 4 then
					-- The floor never rises downstream and meets the river
					-- where the canyon ends: floor_k = max(wanted_k, floor_k+1),
					-- from the end back up to the head.
					local np = #path
					-- (in whole nodes, rounded as the maps store them, so the
					-- game reads exactly this floor)
					local rnd = function(v) return math.floor(v + 0.5) end
					local lv = function(q) return math.max(rnd(mdem[q]), rnd(mlakes[q])) end
					local F = lv(path[np][1]) -- the end meets the river
					path[np][2] = 0
					if joinF and joinF < F then
						F = joinF -- or the floor of the canyon it joins
						path[np][2] = math.max(lv(path[np][1]) - F, 0)
					end
					for k = np - 1, 1, -1 do
						local q = path[k][1]
						local want = lv(q) - rnd(path[k][2])
						if want > F then F = want end
						path[k][2] = math.max(lv(q) - F, 0)
					end
					for _, pd in ipairs(path) do
						if pd[2] > canyon[pd[1]] then canyon[pd[1]] = pd[2] end
					end
					taken[#taken + 1] = {x, y}
					placed = placed + 1
				end
			end
		end
		log(("%d canyons"):format(placed))
	end

	-- Glaciers and deltas reshape the finished landscape, after everything
	-- that depends on the exact river network (canyons above all: they are
	-- chosen among all large upland rivers, so any change to the rivers
	-- anywhere would move them all). The rivers are then re-routed only
	-- where the ground changed (model:reflow), drawing no random numbers.
	-- Valley glaciers of the last ice age: U-shaped troughs, fjords and
	-- terminal moraines (flag 64 in geo).
	if S.glaciers and heat0 then
		-- (the snowline as the mapgen's biomes have it)
		local gchill = S.alpine_snow and (tonumber(CONF.get("alpine_chill")) or 0.24) / S.vscale
			or chill
		local nt, nm = post.glacial_valleys(model, tec.geo, heat0, S.sea_level, gchill, S.vscale, 64,
			{drop = 20})
		log(("glaciers: %d trough cells, %d moraines"):format(nt, nm))
		model:reflow()
	end
	-- Some large rivers have built deltas out into a shallow sea (the open
	-- ocean only, not lakes or basins below sea level).
	local delta_mark = {}
	if S.wetlands then
		local fmin = math.floor(2.5e6 / (S.blocksize * S.blocksize))
		local where = {}
		log(("%d deltas"):format(post.deltas(model, S.sea_level, fmin, S.delta_share, seed32, delta_mark, where,
			S.blocksize, estuary_cells)))
		local off_x = S.center and S.blocksize * X / 2 or 0
		local off_z = S.center and S.blocksize * Y / 2 or 0
		for k = 1, math.min(#where, 5) do
			log(("delta at %d,%d"):format(where[k][1] * S.blocksize - off_x, where[k][2] * S.blocksize - off_z))
		end
		model:reflow()
	end

	local offset_x, offset_y = twist(model.dirs, model.rivers, 5)
	for i = 1, N do
		offset_x[i] = math.min(math.max(offset_x[i] * 256, -128), 127)
		offset_y[i] = math.min(math.max(offset_y[i] * 256, -128), 127)
	end

	local maps = {
		dem = pack(model.dem, 2, true),
		lakes = pack(model.lakes, 2, true),
		dirs = pack(model.dirs, 1, false),
		rivers = pack(model.rivers, 4, false),
		offset_x = pack(offset_x, 1, true),
		offset_y = pack(offset_y, 1, true),
		geo = pack(tec.geo, 1, false),
		plate = pack(tec.plate, 1, false),
		canyon = pack((function()
			local c = {}
			for i = 1, N do c[i] = math.min(math.floor(canyon[i] + 0.5), 255) end
			return c
		end)(), 1, false),
	}
	-- Crags: where the mountains are young (active plate boundaries are
	-- still raising them) and high enough for glaciers to carve them into
	-- aretes and horns. 0..255 per cell; the mapgen adds the crags.
	if S.timeline and (S.crags or 0) > 0 then
		local RS = S.relief_scale * S.vscale
		local crag = {}
		local mdem = model.dem
		local tgeo = tec.geo
		for i = 1, N do
			local up = smoothstep(40, 280, (active[i] + 0.5 * intra[i]) / RS)
			local g = 0
			if heat0 then
				local ela = S.sea_level + (heat0[i] - 20) / chill
				g = smoothstep(ela - 150 * S.vscale, ela + 50 * S.vscale, mdem[i])
			end
			local c = up * (0.3 + 0.7 * g)
			if bit.band(tgeo[i], 2) ~= 0 then c = 0 end -- young volcano cones
			crag[i] = math.floor(c * 255 + 0.5)
		end
		maps.crag = pack(crag, 1, false)
	end
	-- Rock provinces for the bedrock layers and ore veins (geology.lua):
	-- low 3 bits the province, high 5 bits its strength (0..31).
	if S.geology then
		local band = bit.band
		local RS = S.relief_scale * S.vscale
		local tgeo, cont, mdem = tec.geo, tec.cont, model.dem
		local sea = S.sea_level
		local rock, count = {}, {[0] = 0, 0, 0, 0, 0, 0, 0}
		for i = 1, N do
			local g = tgeo[i]
			local young = (active[i] + 0.5 * intra[i]) / RS
			local worn = (old[i] + relict[i]) / RS
			local p, s = 0, 0
			local land = cont[i] > 0.5
			if not land and mdem[i] < sea then
				-- oceanic crust (ridges and island arcs included)
				p = 6
			elseif band(g, 4) ~= 0 then
				p, s = 4, 0.7 -- rift
			elseif band(g, 1) ~= 0 then
				p, s = 5, 0.6 -- volcanic province (and volcanic islands)
			elseif young > 50 then
				p, s = 2, smoothstep(50, 400, young) -- young mountain belt
			elseif worn > 30 or relict_m[i] > 0.4 then
				p, s = 3, math.max(smoothstep(30, 200, worn), relict_m[i]) -- old belt
			elseif band(g, 128) ~= 0 then
				p, s = 1, 1 -- closed basin
			elseif plain[i] > 0.25 or mdem[i] - sea < 40 * S.vscale then
				-- lowlands and plains: sedimentary basins
				p, s = 1, math.max(plain[i], 0.3)
			end
			count[p] = count[p] + 1
			rock[i] = p + 8 * math.floor(s * 31 + 0.5)
		end
		maps.rock = pack(rock, 1, false)
		log(("rock provinces: craton %d, basin %d, young belt %d, old belt %d, rift %d, volcanic %d, oceanic %d")
			:format(count[0], count[1], count[2], count[3], count[4], count[5], count[6]))
	end
	if cp then
		local heat, hum = climate.biome_maps(model.dem, model.rain, S.sea_level, cp)
		-- heat stored +50 (so -50..205), humidity 0..100
		for i = 1, N do heat[i] = heat[i] + 50 end
		maps.heat = pack(heat, 1, false)
		maps.humidity = pack(hum, 1, false)
		-- Atolls: old volcanoes in warm seas whose summit has sunk to about
		-- sea level. The reef kept growing at the surface while they sank,
		-- so the mapgen draws a ring of reef and islets round a lagoon.
		if S.atolls then
			local sea, mdem = S.sea_level, model.dem
			local na = 0
			for _, v in ipairs(tec.volcanoes) do
				if not v.active then
					local cx, cy = math.floor(v.x + 0.5), math.floor(v.y + 0.5)
					local rr = math.max(1, math.floor(v.r * 0.5))
					local top, ci = -1e9, nil
					for y = math.max(cy - rr, 0), math.min(cy + rr, Y - 1) do
						for x = math.max(cx - rr, 0), math.min(cx + rr, X - 1) do
							local i = y * X + x + 1
							if mdem[i] > top then top = mdem[i] end
						end
					end
					if cx >= 0 and cy >= 0 and cx < X and cy < Y then ci = cy * X + cx + 1 end
					-- (heat was stored +50)
					if ci and heat[ci] - 50 >= S.atoll_heat and top <= sea + 12 and top >= sea - 60 then
						v.atoll = true
						na = na + 1
						if na <= 5 then
							local ox = S.center and S.blocksize * X / 2 or 0
							local oz = S.center and S.blocksize * Y / 2 or 0
							log(("atoll at %d,%d"):format(v.x * S.blocksize - ox, v.y * S.blocksize - oz))
						end
					end
				end
			end
			log(("%d atolls"):format(na))
		end
		-- Marshes: floodplains, low coasts and deltas.
		if S.wetlands then
			local fbig = math.floor(1e6 / (S.blocksize * S.blocksize))
			local wet = post.wetlands(model, S.sea_level, fbig, hum, delta_mark, S.vscale)
			local nw = 0
			-- marsh wetness in the low 7 bits, bit 128: on a delta fan
			for i = 1, N do
				if wet[i] > 0.05 then nw = nw + 1 end
				wet[i] = math.floor(wet[i] * 127 + 0.5) + (delta_mark[i] and 128 or 0)
			end
			maps.wet = pack(wet, 1, false)
			log(("wetlands: %d cells"):format(nw))
		end
		maps.rain = pack((function()
			local r = {}
			for i = 1, N do r[i] = model.rain[i] * 50 end -- 50 = average
			return r
		end)(), 1, false)
	end
	local meta = {
		X = X, Y = Y, blocksize = S.blocksize, version = 1,
		volcanoes = tec.volcanoes,
		plates = tec.plates,
		wind_from = cp and cp.wind_from or nil,
		plate_age = S.timeline and S.age or nil,
		planet = S.timeline and S.planet or nil,
	}
	log(("Pregeneration finished in %.1f s"):format((core.get_us_time() - t0) / 1e6))
	return maps, meta
end

return pregenerate
