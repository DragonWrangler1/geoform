-- geoform/pregenerate.lua
-- Builds the world grid: the terrain source (geoform_plates: plate
-- tectonics) sets up crust and uplift, then the
-- landscape evolves over geological time under uplift, river incision
-- (stream power law), hillslope diffusion and isostasy (from mapgen_rivers'
-- terrainlib). Results are written to the world folder.

local modpath = geoform.modpath
local CONF = dofile(modpath .. "/conf.lua")
TERRAINLIB_PATH = modpath .. "/terrainlib_lua/"
local EvolutionModel = dofile(modpath .. "/terrainlib_lua/erosion.lua")
local twist = dofile(modpath .. "/terrainlib_lua/twist.lua")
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

-- A full garbage collection between phases: each phase leaves behind
-- large work tables, and collecting them here keeps the memory peak low
-- (the automatic collector, left alone, can let them pile up by gigabytes).
local function collect()
	collectgarbage()
end

-- Once the grid is made: LuaJIT's compiled code for the pregeneration
-- loops keeps references to the large tables they worked on (as trace
-- constants), so they cannot be collected until it is flushed. Without
-- this, a world's first start kept about 2.5 GB that a later start never
-- has. (jit.flush is allowed to mods; the code is compiled again as needed.)
local function release()
	local jit = rawget(_G, "jit")
	if jit and jit.flush then jit.flush() end
	collectgarbage()
	collectgarbage()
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
	-- the planet seeds everything; the world seed is the plate time
	seed32 = S.noise_seed
	math.randomseed(seed32)
	local t0 = core.get_us_time()

	log(("Pregenerating %dx%d grid (%d nodes per cell, %.1f km wide)"):format(
		X, Y, S.blocksize, X * S.blocksize / 1000))

	-- The terrain source (geoform_plates): crust, uplift and landforms.
	-- Without one, simple noise continents (fallback_terrain.lua).
	local source = geoform.terrain_source
	if not source then
		core.log("warning", "[geoform] No terrain source mod is enabled (such as geoform_plates): "
			.. "using simple noise continents, with no plates or volcanoes")
		source = dofile(modpath .. "/fallback_terrain.lua")
	end
	local tec = source.generate({
		seed = seed32, X = X, Y = Y, cell = S.blocksize, vscale = S.vscale,
		relief_scale = S.relief_scale, age = S.age, planet = S.planet,
		cycle = (S.cycle_length or 0) / 1000,
		settings = S, conf = CONF,
		log = function(m) log(source.name .. ": " .. m) end,
	})
	local base, static, active, old = tec.base, tec.static, tec.active, tec.old
	local intra, relict, plain, relict_m = tec.intra, tec.relict, tec.plain, tec.relict_m
	log(("%s done in %.1f s"):format(source.name, (core.get_us_time() - t0) / 1e6))
	collect()

	-- Lengths, areas and rates of the landscape model are set for cells of
	-- 30 nodes and converted with RS (cell size / 30), so a world of the
	-- same extent comes out the same at any resolution.
	local RS = S.blocksize / 30
	-- Small-scale roughness that the rivers organise into drainage networks.
	local function rough_map(sd)
		local sp = 160 / RS -- (4800 nodes)
		-- (octaves finer than a cell are left out)
		local oct = 6
		while oct > 1 and sp / 2 ^ (oct - 1) < 1 do oct = oct - 1 end
		return ValueNoiseMap({
			offset = 0, scale = 1, seed = sd,
			spread = {x = sp, y = sp, z = sp}, octaves = oct, persistence = 0.55,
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

	-- (river erosion moves upstream as a wave K * A^m cells per unit of
	-- time, A the catchment in cells; hillslope diffusion is per cell^2)
	local erosion_K = S.erosion_K * RS ^ (2 * S.erosion_m - 1)
	local model = EvolutionModel({
		K = erosion_K, m = S.erosion_m, d = S.diffusion / (RS * RS),
		compensation_radius = S.compensation_radius / RS,
		sea_level = S.sea_level,
		ocean_outlet = true,
		coarse_isostasy = true,
	})
	model.dem = dem
	model:define_isostasy(ref)

	-- How easily the ground erodes, per cell (geoform_geology: harder
	-- rock in cratons, old mountain belts and lava fields, softer in
	-- sedimentary basins and rifts). Uniform without crust steps.
	local features = {}
	local erod = {}
	do
		for i = 1, N do erod[i] = 1 end
		geoform.run_pregen_steps("crust", {erodibility = erod, terrain = tec, dem = dem,
			settings = S, conf = CONF, log = log, seed = seed32, X = X, Y = Y, model = model}, features)
		if #features > 0 then
			local K = {}
			for i = 1, N do K[i] = erosion_K * erod[i] end
			model.params.K = K
		end
	end

	-- Climate (geoform_climate): rainfall weights river flow (and so
	-- erosion) at every step. Without a climate model the rain is even and
	-- the biomes follow the game's heat/humidity noise.
	local cp = geoform.climate_model and geoform.climate_model.start({settings = S,
		seed = seed32, log = log})
	local function update_rain()
		if cp then model.rain = cp.rain(model.dem, S.sea_level, model.rain) end
	end

	-- Extra, local smoothing (diffusion) on plains and worn hill country,
	-- land only: flattens plains and rounds old hills.
	-- (3 passes a step for cells of 30 nodes: more passes on a finer grid,
	-- weaker ones on a coarser grid, for the same smoothing in nodes)
	local sm_amount = 3 / (RS * RS)
	local sm_passes = math.max(1, math.ceil(sm_amount - 1e-9))
	local sm_k = sm_amount / sm_passes
	local sw = {}
	for i = 1, N do sw[i] = (0.45 * plain[i] + 0.3 * relict_m[i]) * sm_k end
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

	-- Time-lapse of the landscape's history (geoform_worldmap plays it):
	-- a small height map of the whole grid at the start, after every
	-- erosion step and when the grid is done. Per frame and pixel: height
	-- (2 bytes, big-endian, signed) and 1 byte, 1 where a lake stands.
	local TL_W = 512
	local TL_H = math.max(1, math.floor(TL_W * Y / X + 0.5))
	local tl_frames = {}
	local function tl_frame(lakes)
		local px, k = {}, 0
		for py = 0, TL_H - 1 do
			local cy = math.min(math.floor((py + 0.5) * Y / TL_H), Y - 1)
			for qx = 0, TL_W - 1 do
				local cx = math.min(math.floor((qx + 0.5) * X / TL_W), X - 1)
				local i = cy * X + cx + 1
				local h = math.floor(dem[i] + 0.5)
				if h < -32768 then h = -32768 elseif h > 32767 then h = 32767 end
				if h < 0 then h = h + 65536 end
				-- (lakes above sea level: during the erosion the open sea
				-- has the sea level as its lake surface)
				local l = lakes and lakes[i]
				local lake = l and l > dem[i] + 0.5 and l > S.sea_level + 0.5 and 1 or 0
				k = k + 1
				px[k] = BYTE[math.floor(h / 256)] .. BYTE[h % 256] .. BYTE[lake]
			end
		end
		tl_frames[#tl_frames + 1] = table.concat(px)
	end
	tl_frame(nil)
	local dem0 = S.sediment > 0 and {} or nil
	local sed_in, sed_laid = 0, 0
	local niter = math.max(1, math.ceil(S.evol_time / S.evol_time_step))
	local dt = S.evol_time / niter
	local ref_new = {X = X, Y = Y}
	for it = 1, niter do
		local t1 = core.get_us_time()
		model:diffuse(dt)
		smooth_local(sm_passes)
		update_rain()
		model:flow()
		if S.sediment > 0 then
			-- (the terrain before erosion: the material eroded is the
			-- difference, carried down and laid down by model:deposit)
			for i = 1, N do dem0[i] = dem[i] end
		end
		-- (feature mods' erosion, e.g. geoform_meanders' lateral erosion)
		geoform.run_pregen_steps("erosion", {model = model, it = it, niter = niter, dt = dt,
			erodibility = erod, settings = S, conf = CONF, log = log, seed = seed32, X = X, Y = Y}, features)
		model:erode(dt)
		if S.sediment > 0 then
			-- (the slope a load needs is per cell)
			local eroded, laid = model:deposit(dem0, S.sediment / RS)
			sed_in, sed_laid = sed_in + eroded, sed_laid + laid
		end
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
		tl_frame(model.lakes)
		log(("evolution step %d/%d (%.1f s)"):format(it, niter, (core.get_us_time() - t1) / 1e6))
	end
	if S.sediment > 0 then
		log(("sediment: %.0f%% of the eroded material laid down on land, in lakes and on shelves")
			:format(100 * sed_laid / math.max(sed_in, 1)))
	end
	dem0 = nil
	collect()
	-- Young volcanoes sit on top of the eroded landscape; rivers are
	-- routed around them by the final flow pass.
	local young = tec.young
	for i = 1, N do dem[i] = dem[i] + young[i] end
	-- Sea-level biome heat (it does not depend on the terrain): sets the
	-- snowline for glacial erosion and the crags.
	local heat0
	if cp then heat0 = cp.biome_maps(dem, model.rain, S.sea_level) end
	local chill = (tonumber(CONF.get("altitude_chill")) or 0.06) / S.vscale
	if S.glacial_erosion and heat0 then
		log(("glacial erosion: %d cells above the snowline worn down"):format(
			post.glacial_buzzsaw(dem, heat0, N, S.sea_level, chill, S.vscale)))
	end
	if S.landslides then
		log(("landslides: %d cells over the threshold slope"):format(
			post.landslides(dem, X, Y, S.sea_level, 1.2, S.blocksize)))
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
		-- (the cut is ki * sqrt(flow in cells): scaled to 30-node cells)
		local nc, nf = post.lake_sediment(model, 0.25, 0.05 * RS, 30 * S.vscale, S.sea_level)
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
		log(("%d estuaries"):format(post.estuaries(model, S.sea_level, fmin, {record = estuary_cells,
			cell_scale = 1 / RS})))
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
		local ns, nd = post.terminal_lakes(model, sea, evap, math.max(1, math.floor(12 / (RS * RS) + 0.5)))
		log(("lakes: %d shrunk to salt lakes, %d dried out"):format(ns, nd))
	end
	if S.basins then
		log(("closed basins below sea level: %d cells"):format(
			post.inland_basins(model, tec.geo, S.sea_level, 128, math.max(1, math.floor(20 / (RS * RS) + 0.5)))))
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

	-- Grid features from feature mods reshape the finished landscape, after
	-- everything that depends on the exact river network (canyons above
	-- all: they are chosen among all large upland rivers, so any change to
	-- the rivers anywhere would move them all): geoform_glaciers (valley
	-- glaciers, fjords and terminal moraines, flag 64 in geo), then
	-- geoform_wetlands (deltas). The rivers are then re-routed only where
	-- the ground changed (model:reflow), drawing no random numbers.
	collect()
	geoform.run_pregen_steps("landscape", {model = model, geo = tec.geo, heat = heat0,
		settings = S, chill = chill, conf = CONF, log = log, seed = seed32, X = X, Y = Y,
		estuaries = estuary_cells}, features)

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
	tl_frame(model.lakes)
	do
		local dp = geoform.datapath
		core.mkdir(dp)
		core.safe_file_write(dp .. "timelapse.bin", core.compress(core.write_json({
			w = TL_W, h = TL_H, frames = #tl_frames, sea = S.sea_level,
			-- the erosion steps' times (the evolution runs from 0 to 1)
			steps = niter,
		}) .. "\n" .. table.concat(tl_frames), "zstd"))
		tl_frames = nil
	end
	-- Grid maps from feature mods (geoform_crags: where the mountains are
	-- young and glacier-carved).
	collect()
	geoform.run_pregen_steps("maps", {model = model, maps = maps, pack = pack, geo = tec.geo, seed = seed32,
		heat = heat0, chill = chill, active = active, intra = intra, terrain = tec,
		settings = S, conf = CONF, log = log, X = X, Y = Y}, features)
	if cp then
		local heat, hum = cp.biome_maps(model.dem, model.rain, S.sea_level)
		-- heat stored +50 (so -50..205), humidity 0..100
		for i = 1, N do heat[i] = heat[i] + 50 end
		maps.heat = pack(heat, 1, false)
		maps.humidity = pack(hum, 1, false)
		-- Grid features that need the climate (geoform_atolls: sunken
		-- volcanoes in warm seas; geoform_wetlands: the marsh map).
		collect()
		geoform.run_pregen_steps("climate", {model = model, maps = maps, pack = pack,
			heat = heat, hum = hum, volcanoes = tec.volcanoes, settings = S, conf = CONF,
			log = log, X = X, Y = Y}, features)
		maps.rain = pack((function()
			local r = {}
			for i = 1, N do r[i] = model.rain[i] * 50 end -- 50 = average
			return r
		end)(), 1, false)
	end
	if cp then table.insert(features, 1, "climate") end
	local meta = {
		X = X, Y = Y, blocksize = S.blocksize, version = 1,
		volcanoes = tec.volcanoes,
		plates = tec.plates,
		wind_from = cp and cp.wind_from or nil,
		plate_age = S.age,
		-- (a string: an empty JSON list would be written as null)
		features = table.concat(features, ","),
		planet = S.planet,
	}
	if cp and cp.finish then cp.finish() end
	log(("Pregeneration finished in %.1f s"):format((core.get_us_time() - t0) / 1e6))
	return maps, meta
end

return pregenerate, release
