-- geoform: river erosion map generator (the terrain source, plate
-- tectonics, is geoform_plates).
-- By DragonWrangler1. Based on mapgen_rivers by Gaël de Sailly (LGPLv3);
-- see README.md.

geoform = {}
local modpath = core.get_modpath(core.get_current_modname())
geoform.modpath = modpath
core.ipc_set("geoform:modpath", modpath)

-- Registration order of an ore or decoration from its key in
-- core.registered_ores / core.registered_decorations (kind "ore" or
-- "decoration"). Unnamed ones are keyed by the engine's handle, which
-- holds the index in its low 18 bits (XOR a fixed salt) under a random
-- uid, so sorting the handles themselves gives a different order every
-- run. Named ores have no index here and sort last, by name.
local HANDLE_SALT = 0x00585e6f
function geoform.registration_index(key, kind)
	if type(key) == "number" then
		return bit.band(bit.bxor(key, HANDLE_SALT), 0x3FFFF)
	end
	if kind == "decoration" then return core.get_decoration_id(key) or 1e9 end
	return 1e9
end

-- Sorts a list of {key = ...} entries into registration order.
function geoform.sort_registered(list, kind)
	local idx = geoform.registration_index
	table.sort(list, function(a, b)
		local ia, ib = idx(a.key, kind), idx(b.key, kind)
		if ia ~= ib then return ia < ib end
		return tostring(a.key) < tostring(b.key)
	end)
end
local CONF = dofile(modpath .. "/conf.lua")
local worldpath = core.get_worldpath()
-- World files: geoform/ (the grid) and geoform.conf (the settings
-- snapshot).
local datapath = worldpath .. "/geoform/"
geoform.datapath = datapath

if core.get_mapgen_setting("mg_name") ~= "singlenode" then
	core.set_mapgen_setting("mg_name", "singlenode", true)
	core.log("warning", "[geoform] Mapgen set to singlenode")
end

----------------------------------------------------------------------------
-- Settings: global defaults, snapshotted per world on first use so that
-- changing them later cannot alter an existing world's geography.
----------------------------------------------------------------------------

local wconf = Settings(worldpath .. "/geoform.conf")
local function setting(name, default)
	local v = wconf:get(name)
	if v == nil then
		v = CONF.get(name)
		if v == nil then v = tostring(default) end
		wconf:set(name, v)
	end
	if type(default) == "number" then return tonumber(v) or default end
	if type(default) == "boolean" then return v == "true" end
	return v
end

-- A feature mod's own world setting: geoform_<name> from minetest.conf,
-- snapshotted in the world's geoform.conf on first use like Geoform's own
-- (for settings that shape the grid). Call at load time.
function geoform.world_setting(name, default)
	local v = setting(name, default)
	wconf:write()
	return v
end

-- The world seed picks a planet and a moment in its plate history. Each
-- planet is a window of 12000 seeds (rounded up to whole plate cycles):
-- seeds 0-11999 are planet 0, 12000-23999 planet 1, and so on, with no
-- upper limit. Within the window the seed is the plate time, 1000 seeds
-- per unit (0 = one supercontinent, 1000 = furthest apart, in
-- subcontinents, 2000 = gathered into a new supercontinent, which then
-- breaks up again; see cycle_length). Everything else comes from the
-- planet.
local function seed_string()
	return tostring(core.get_mapgen_setting("seed") or "0")
end
-- Worlds made before 2026-12-27 (seed scheme 1) took the seed modulo
-- 2000000 as the plate time, so huge seeds wrapped onto about 167 planets.
local function seed_time_wrapped()
	local n = 0
	for d in seed_string():gmatch("%d") do n = (n * 10 + tonumber(d)) % 2000000 end
	return n / 1000
end
-- The seed split into whole windows of wn seeds and the rest (exact for
-- any 64-bit seed: the quotient stays below 2^53).
local function seed_divmod(wn)
	local q, r = 0, 0
	for d in seed_string():gmatch("%d") do
		r = r * 10 + tonumber(d)
		local k = math.floor(r / wn)
		q, r = q * 10 + k, r - k * wn
	end
	return q, r
end

local S = {
	sea_level = tonumber(core.get_mapgen_setting("water_level")) or 1,
	grid_x = setting("grid_x_size", 1031),
	grid_z = setting("grid_z_size", 1031),
	blocksize = setting("blocksize", 60),
	center = setting("center", true),
	vscale = setting("vertical_scale", 1.0),
	relief_scale = setting("relief_scale", 0.5),
	canyons = setting("canyons", 1.0),
	-- seas trapped between colliding continents become closed basins;
	-- lakes in dry country shrink to salt lakes or dry out
	basins = setting("basins", true),
	lake_evaporation = setting("lake_evaporation", 3.0),
	-- some active volcanoes have lava running down their creek beds
	-- the highest summits are always snow, ice or bare rock
	alpine_snow = setting("alpine_snow", true),
	-- slot canyons that wind, pinch and widen, with undercut walls
	winding_slots = setting("winding_slots", true),
	-- (geoform sets the height range of every biome, so game limits made
	-- for the engine's low terrain no longer cut biomes off on hills)
	biome_highland_scale = setting("biome_highland_scale", 3),
	-- plate cycle in seeds (0: free-running history)
	cycle_length = setting("cycle_length", 2000),
	plate_age = setting("plate_age", -1), -- plate time; -1: from the world seed
	lake_max_area = setting("lake_max_area", 3.0),
	estuaries = setting("estuaries", true),
	coastal_river_min = setting("coastal_river_min", 40000),
	-- physically based shaping
	glacial_erosion = setting("glacial_erosion", true),
	landslides = setting("landslides", true),
	lake_sediment = setting("lake_sediment", true),
	ocean_compress = setting("ocean_compress", true),
	max_height = setting("max_height", 0),
	max_depth = setting("max_depth", 200),
	erosion_K = setting("river_erosion_coef", 0.5),
	erosion_m = setting("river_erosion_power", 0.4),
	diffusion = setting("diffusive_erosion", 0.5),
	sediment = setting("sediment_transport", 1),
	compensation_radius = setting("compensation_radius", 50),
	evol_time = setting("evol_time", 10),
	evol_time_step = setting("evol_time_step", 1),
	min_catchment = setting("min_catchment", 1200),
	river_widening_power = setting("river_widening_power", 0.5),
	riverbed_slope = setting("riverbed_slope", 0.4),
	distort = setting("distort", 0.45),
}
wconf:write()
do
	-- How this world reads its seed, fixed when it is made: worlds that
	-- were started before (with a grid or a planet on record) keep the
	-- old, wrapping scheme.
	local f = io.open(datapath .. "meta.json", "r")
	if f then f:close() end
	local started = f or wconf:get("planet")
	local scheme = tonumber(wconf:get("seed_scheme"))
	if not scheme then
		scheme = started and 1 or 2
		wconf:set("seed_scheme", tostring(scheme))
	end
	-- How rivers are drawn into the map, fixed when the world is made, so
	-- new chunks match the old ones: 1, a bed that deepens steadily from
	-- the banks; 2, depth growing with the river's width, steep banks and
	-- a flat bed, and meanders on lowland rivers. Worlds started before
	-- keep 1.
	local rs = tonumber(wconf:get("river_style"))
	if not rs then
		rs = started and 1 or 2
		wconf:set("river_style", tostring(rs))
	end
	S.river_style = rs
	-- Spread of the horizontal distortion, in nodes, fixed when the world
	-- is made: 3.2 cells, so the distortion has the same shape at any
	-- block size and never shifts a column past its neighbour (which
	-- draws terrain twice or mirrored: rivers looping or entering from
	-- the side). Worlds started before keep 64 nodes.
	local ds = tonumber(wconf:get("distort_spread"))
	if not ds then
		ds = started and 64 or 3.2 * S.blocksize
		wconf:set("distort_spread", tostring(ds))
	end
	S.distort_spread = ds
	-- How the horizontal warps combine, fixed when the world is made: 1,
	-- added together (they can fold the terrain where they are steep); 2,
	-- applied one after the other, which never folds it (grid.lua).
	-- Worlds started before keep 1.
	local wst = tonumber(wconf:get("warp_style"))
	if not wst then
		wst = started and 1 or 2
		wconf:set("warp_style", tostring(wst))
	end
	S.warp_style = wst
	-- each window of replayed history is a new planet (the window is
	-- history.lua's: 12000 seeds, rounded up to whole cycles)
	local cy = (S.cycle_length or 0) / 1000
	if cy > 0 then cy = math.max(cy, 0.5) end
	local win = cy > 0 and cy * math.ceil(12 / cy) or 12
	if S.plate_age >= 0 or scheme == 1 then
		S.age = S.plate_age >= 0 and S.plate_age or seed_time_wrapped()
		S.planet = math.floor(S.age / win + 1e-9)
		S.planet_time = math.max(S.age - S.planet * win, 0)
	else
		local wn = math.floor(win * 1000 + 0.5)
		local q, r = seed_divmod(wn)
		S.planet, S.planet_time, S.window_seeds = q, r / 1000, wn
		-- The history runs on a clock within the first ~2000 units: the
		-- planets below that are at their own time (as in scheme 1), and
		-- the ones above reuse those clock windows, with their own seed.
		local K = math.ceil(2000000 / wn)
		S.age = ((q < K and q or q % K) * wn + r) / 1000
	end
	-- (for listing a planet's seeds: scheme, and seeds per planet)
	S.seed_scheme = (S.plate_age >= 0) and 0 or scheme
	S.window_seeds = S.window_seeds or math.floor(win * 1000 + 0.5)
	wconf:set("planet", ("%d"):format(S.planet)) -- (for tools/preview.py)
	wconf:write()
end
-- one fixed number seeds all the randomness (the planet), not the world seed
S.noise_seed = ((S.planet % 2147483647) * 7919 + 104729) % 2147483647
S.noise_offset = S.noise_seed % 1073741824
core.log("action", ("[geoform] planet %d, plate time %.3f"):format(S.planet, S.planet_time))
geoform.settings = S

----------------------------------------------------------------------------
-- Grid: load from the world folder, or pregenerate on first start.
----------------------------------------------------------------------------

local MAPS = {"dem", "lakes", "dirs", "rivers", "offset_x", "offset_y", "geo", "plate"}
-- Worlds made before the climate model have no climate maps.
local OPTIONAL_MAPS = {"heat", "humidity", "rain", "canyon", "wetup", "crag", "rock", "wet"}

-- A grid map a feature mod adds at pregeneration (ctx.maps[name]), saved
-- and loaded with the grid. Call at load time.
function geoform.register_grid_map(name)
	for _, n in ipairs(OPTIONAL_MAPS) do if n == name then return end end
	OPTIONAL_MAPS[#OPTIONAL_MAPS + 1] = name
end

local function read_file(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local d = f:read("*a")
	f:close()
	return d
end

local function load_grid()
	local metastr = read_file(datapath .. "meta.json")
	if not metastr then return nil end
	local meta = core.parse_json(metastr)
	local maps = {}
	for _, name in ipairs(MAPS) do
		local d = read_file(datapath .. name .. ".bin")
		if not d then return nil end
		maps[name] = core.decompress(d, "zstd")
	end
	for _, name in ipairs(OPTIONAL_MAPS) do
		local d = read_file(datapath .. name .. ".bin")
		if d then maps[name] = core.decompress(d, "zstd") end
	end
	return maps, meta
end

local function save_grid(maps, meta)
	core.mkdir(datapath)
	for _, name in ipairs(MAPS) do
		core.safe_file_write(datapath .. name .. ".bin", core.compress(maps[name], "zstd"))
	end
	for _, name in ipairs(OPTIONAL_MAPS) do
		if maps[name] then
			core.safe_file_write(datapath .. name .. ".bin", core.compress(maps[name], "zstd"))
		end
	end
	core.safe_file_write(datapath .. "meta.json", core.write_json(meta))
end

-- Wet water reaching each cell along the river network: every cell adds
-- 0 (humidity 28 or less) to 1 (40 or more), summed downstream, itself
-- included. A stream has water once this passes ~0.5, so it never dries up
-- below a wet stretch. Stored x50 (u1). Built from dirs and humidity, also
-- added to older worlds on load.
local function make_wetup(maps, meta)
	local X, Y = meta.X, meta.Y
	local N = X * Y
	local dirs, hum = maps.dirs, maps.humidity
	local sbyte, schar = string.byte, string.char
	local down, indeg, w = {}, {}, {}
	for i = 1, N do indeg[i] = 0 end
	for i = 1, N do
		local d = sbyte(dirs, i)
		local k = 0
		if d == 1 then k = i + X elseif d == 2 then k = i + 1
		elseif d == 3 then k = i - X elseif d == 4 then k = i - 1 end
		if k < 1 or k > N then k = 0 end
		down[i] = k
		if k > 0 then indeg[k] = indeg[k] + 1 end
		local t = (sbyte(hum, i) - 28) / 12
		if t < 0 then t = 0 elseif t > 1 then t = 1 end
		w[i] = t * t * (3 - 2 * t)
	end
	local queue, qh, qt = {}, 1, 0
	for i = 1, N do
		if indeg[i] == 0 then qt = qt + 1; queue[qt] = i end
	end
	while qh <= qt do
		local i = queue[qh]; qh = qh + 1
		local k = down[i]
		if k > 0 then
			w[k] = w[k] + w[i]
			local c = indeg[k] - 1
			indeg[k] = c
			if c == 0 then qt = qt + 1; queue[qt] = k end
		end
	end
	local parts, chunk = {}, {}
	for i = 1, N do
		local v = math.floor(w[i] * 50 + 0.5)
		chunk[#chunk + 1] = schar(v > 255 and 255 or v)
		if #chunk >= 4096 then parts[#parts + 1] = table.concat(chunk); chunk = {} end
	end
	parts[#parts + 1] = table.concat(chunk)
	return table.concat(parts)
end

core.ipc_set("geoform:modpath", modpath)

core.ipc_set("geoform:settings", S)

----------------------------------------------------------------------------
-- Biome control (biomes.lua): rules from mods, then the world file.
----------------------------------------------------------------------------

geoform.biome_rules = {}
-- Mods may set a biome's range or climate, or turn it off, before the
-- game starts: geoform.biome_rule("mountain", {off = true}) or
-- geoform.biome_rule("desert", {y_max = 400}). Fields: off, y_min, y_max,
-- heat, humidity, weight, above. y values are absolute heights.
-- geoform.mesa_biome = "mesa" makes a biome the cover of the mesas.
function geoform.biome_rule(name, rule)
	local r = geoform.biome_rules[name] or {}
	for k, v in pairs(rule) do r[k] = v end
	geoform.biome_rules[name] = r
end

-- Biome sets (geoform_palette): functions that replace the game's biomes,
-- run once all mods are loaded, before biome control reads the biomes.
local biome_sets = {}
function geoform.register_biome_set(fn)
	biome_sets[#biome_sets + 1] = fn
end
core.register_on_mods_loaded(function()
	for _, fn in ipairs(biome_sets) do fn() end
end)

local BIO = dofile(modpath .. "/biomes.lua")
core.register_on_mods_loaded(function()
	local rules = {}
	-- shipped profiles for loaded mods, then mod rules, then the world file
	-- (the base game's first, so a mod re-registering its biomes wins)
	local files = core.get_dir_list(modpath .. "/profiles", false) or {}
	table.sort(files, function(a, b)
		if (a == "default.conf") ~= (b == "default.conf") then return a == "default.conf" end
		return a < b
	end)
	for _, f in ipairs(files) do
		local mod = f:match("^(.+)%.conf$")
		if mod and core.get_modpath(mod) then
			BIO.read_rules(modpath .. "/profiles/" .. f, rules)
		end
	end
	for name, r in pairs(geoform.biome_rules) do
		if type(r) == "table" then
			rules[name] = rules[name] or {}
			for k, v in pairs(r) do rules[name][k] = v end
		end
	end
	rules.mesa_biome = geoform.mesa_biome or rules.mesa_biome
	BIO.read_rules(worldpath .. "/geoform_biomes.conf", rules)
	local res = BIO.resolve(S.sea_level, S.biome_highland_scale, rules)
	geoform.biomes = res
	core.ipc_set("geoform:biomes", res)
	local lines = BIO.report(res)
	core.safe_file_write(worldpath .. "/geoform_biomes.txt",
		"# Biome heights as geoform uses them (written at every start).\n" ..
		"# Override in geoform_biomes.conf: 'name = off' or 'name.y_max = 400'.\n" ..
		table.concat(lines, "\n") .. "\n")
	core.log("action", ("[geoform] Biome control: %d biomes, see geoform_biomes.txt"):format(#lines))
end)

core.register_chatcommand("geoform_biomes", {
	params = "[name filter]",
	description = "Show the heights geoform gives the biomes",
	func = function(_, param)
		if not geoform.biomes then return false, "Biome control is off in this world." end
		local lines = BIO.report(geoform.biomes, param ~= "" and param or nil)
		if #lines == 0 then return false, "No biome matches." end
		return true, table.concat(lines, "\n")
	end,
})

-- Grid features: feature mods that reshape the world grid register a step
-- here at load time. Pregeneration runs each step of a stage in order
-- (unless the world's geoform.conf sets <name> = false) and records the
-- names in the grid's meta.json (features, comma-separated); a grid is built once, so enabling or
-- disabling such a mod later changes nothing in that world.
-- Steps of a stage run by `order` (default 0), then in registration order;
-- a mod may register several steps under one name.
-- Stages:
--   crust      before the erosion, on the starting landscape. ctx:
--              erodibility (per cell, 1 to start with: a step multiplies
--              it, lower for harder rock), terrain (the terrain source's
--              fields), dem (the starting heights), settings, conf, log,
--              seed (32-bit), X, Y, model.
--   erosion    at every step of the erosion, once the rivers are routed and
--              before they cut down (ground a step lowers is carried off
--              as sediment with what they erode; keep model.lakes at
--              least at the ground). ctx: model (dem, and this step's
--              dirs, rivers and lakes), it, niter (the step and their
--              number), dt, erodibility, settings, conf, log, seed, X, Y.
--              The return value is ignored: the rivers are routed again
--              at the next step.
--   landscape  after the canyons, on the finished landscape. ctx: model
--              (the eroded grid), geo, heat (sea-level biome heat per cell,
--              may be nil), settings (geoform.settings), chill (altitude
--              chill per node of height), conf (global settings), log,
--              seed (32-bit), X, Y (grid size), estuaries (cells of the
--              estuary mouths). fn returns true if it changed the ground
--              (the rivers are then re-routed where it did).
--   maps       once the grid's main maps are made, before the rock
--              provinces and the climate. ctx: model, maps, pack (as for
--              climate), geo, heat (sea-level biome heat per cell, may be
--              nil), chill, active and intra (uplift at active plate
--              boundaries and inside the plates, per cell), settings,
--              conf, log, X, Y.
--   climate    once the biome climate is known (worlds with a climate
--              model only). ctx: model, maps (the maps being saved: add
--              one with maps[name] = ctx.pack(values, bytes, signed)),
--              heat (biome heat per cell, stored +50), hum (humidity),
--              volcanoes (meta.json's list: set fields to keep them),
--              settings, conf, log, X, Y.
local PREGEN_STEPS = {}
function geoform.register_pregen_step(name, stage, fn, order)
	PREGEN_STEPS[#PREGEN_STEPS + 1] = {name = name, stage = stage, fn = fn,
		order = order or 0, n = #PREGEN_STEPS}
end

-- Runs a stage's steps (from pregenerate.lua); adds their names to ran.
function geoform.run_pregen_steps(stage, ctx, ran)
	local list = {}
	for _, s in ipairs(PREGEN_STEPS) do
		if s.stage == stage and wconf:get_bool(s.name, true) then list[#list + 1] = s end
	end
	table.sort(list, function(a, b)
		if a.order ~= b.order then return a.order < b.order end
		return a.n < b.n
	end)
	local seen = {}
	for _, n in ipairs(ran) do seen[n] = true end
	for _, s in ipairs(list) do
		if s.fn(ctx) then ctx.model:reflow() end
		if not seen[s.name] then
			seen[s.name] = true
			ran[#ran + 1] = s.name
		end
	end
end

-- The terrain source (geoform_plates): one provider. Without one, new
-- worlds get simple noise continents (fallback_terrain.lua). source.generate(ctx) is called at pregeneration with ctx = {seed,
-- X, Y, cell, vscale, relief_scale, age (plate time), cycle (plate cycle,
-- in thousands of seeds; 0 = none), settings, conf, log}; it may use
-- math.random (seeded by the core) and returns per grid cell (index
-- y * X + x + 1):
--   base, static, active, old, intra, relict, young  heights: isostatic
--       crust, relief from the start, relief raised over the erosion
--       (active boundaries, plate interiors), ancient ranges (raised early,
--       then left), worn hill country, and young volcanoes added after it
--   plain, relict_m  0..1: plains and old hill country (extra smoothing)
--   cont  0..1: continental crust
--   geo   flags (see grid.lua, G.GEO_*), plate (plate index per cell)
-- and volcanoes (list of {x, y, ...} in cells, see grid.lua), plates (the
-- plate list, saved in meta.json), optionally rework (roughness that moves
-- with the continents: {FI, FIP, w, seed_new, seed_old}). source.name names
-- it in the log.
function geoform.register_terrain_source(source)
	if geoform.terrain_source then error("[geoform] a terrain source is already registered") end
	geoform.terrain_source = source
end

-- The climate model (geoform_climate): one provider, model.start(ctx) is
-- called at pregeneration with ctx = {settings, seed, log} (it may draw
-- from math.random, at a fixed point) and returns an object with
-- rain(dem, sea, prev) (rain per cell, 1 = average), biome_maps(dem, rain,
-- sea) (biome heat and humidity per cell, heat at sea level) and wind_from
-- (degrees, saved in meta.json).
function geoform.register_climate_model(model)
	if geoform.climate_model then error("[geoform] a climate model is already registered") end
	geoform.climate_model = model
end

-- Stream passes (geoform_lava, geoform_crags, geoform_lakeshores,
-- geoform_mesas):
-- make(G) is called with each loaded copy of the world grid (here, and in
-- every mapgen thread through geoform.mapgen.register_stream_pass) and
-- returns fn(ctx), run in the grid's column generation at the given stage,
-- by order within it (see grid.lua, G.add_stream_pass).
local STREAM_PASSES = {}
local G
function geoform.register_stream_pass(make, stage, order)
	STREAM_PASSES[#STREAM_PASSES + 1] = {make = make, stage = stage, order = order}
	if G then G.add_stream_pass(make(G), stage, order) end
end
local function load_G()
	if not G then
		G = dofile(modpath .. "/grid.lua")
		for _, p in ipairs(STREAM_PASSES) do G.add_stream_pass(p.make(G), p.stage, p.order) end
	end
	return G
end

core.register_on_mods_loaded(function()
	local maps, meta = load_grid()
	local release_memory -- set when the grid is made now
	if maps then
		core.log("action", "[geoform] Loaded world grid")
		-- grid features enabled now but not in this grid, or the reverse
		if type(meta.features) == "string" then
			local built, now = {}, {}
			for n in meta.features:gmatch("[^,]+") do built[n] = true end
			local warned = {}
			if geoform.climate_model then
				now.climate = true
				-- (grids made before features were recorded have wind_from)
				if not built.climate and not meta.wind_from then
					core.log("warning", "[geoform] This world's grid was built without climate; "
						.. "it applies only to new worlds")
				end
			end
			for _, s in ipairs(PREGEN_STEPS) do
				now[s.name] = true
				if not built[s.name] and not warned[s.name] then
					warned[s.name] = true
					core.log("warning", ("[geoform] This world's grid was built without %s; "
						.. "it applies only to new worlds"):format(s.name))
				end
			end
			for n in pairs(built) do
				if not now[n] then
					core.log("warning", ("[geoform] This world's grid was built with %s, "
						.. "which is no longer enabled; the grid keeps it"):format(n))
				end
			end
		end
	else
		core.log("action", "[geoform] Generating world grid, this may take a while...")
		local pregenerate
		pregenerate, release_memory = dofile(modpath .. "/pregenerate.lua")
		maps, meta = pregenerate()
		save_grid(maps, meta)
	end
	if maps.humidity and (not maps.wetup or not read_file(datapath .. "wetup.v2")) then
		local t0 = core.get_us_time()
		maps.wetup = make_wetup(maps, meta)
		core.safe_file_write(datapath .. "wetup.bin", core.compress(maps.wetup, "zstd"))
		core.safe_file_write(datapath .. "wetup.v2", "")
		core.log("action", ("[geoform] Built upstream wetness map (%.1f s)")
			:format((core.get_us_time() - t0) / 1e6))
	end
	-- (after pregeneration: free its memory now, see pregenerate.lua)
	if release_memory then
		release_memory()
		release_memory = nil
	end
	geoform.meta = meta
	geoform.maps = maps
	-- Shared with the mapgen threads. Strings are copied, not re-encoded.
	core.ipc_set("geoform:maps", maps)
	core.ipc_set("geoform:meta", meta)
	-- Used by tools/preview.py: build the grid, then stop.
	if CONF.get_bool("pregen_only", false) then
		core.request_shutdown("geoform: grid ready")
	end
end)

----------------------------------------------------------------------------
-- Schematic decorations: hand registered handles to the mapgen threads
-- (placing by table from a thread would register a new object per call).
----------------------------------------------------------------------------


-- Their sizes go too: a tree that would stick out of the top of the
-- generated area is left out instead of cut off, or, if it is a giant,
-- placed later from here (giants.lua).
--
-- The engine decides a schematic's node and y-slice probabilities with an
-- unseeded random when Lua places it, so the same chunk would get
-- differently shaped trees each time it is generated. Schematics with
-- probabilities are therefore resolved here into SCHEM_VARIANTS fixed
-- variants (seeded), and the mapgen picks one per tree by position.
local SCHEM_VARIANTS = 8
local PROB_ALWAYS = 255

local function has_probs(t)
	for _, n in ipairs(t.data) do
		if (n.prob or PROB_ALWAYS) < PROB_ALWAYS then return true end
	end
	for _, s in ipairs(t.yslice_prob or {}) do
		if (s.prob or PROB_ALWAYS) < PROB_ALWAYS then return true end
	end
	return false
end

-- One variant: each node is kept or dropped as the engine would decide it,
-- and y slices that fail are removed (the engine places the slices above
-- one lower).
local function resolve_probs(t, seed)
	local r = PcgRandom(seed)
	local sx, sy, sz = t.size.x, t.size.y, t.size.z
	local sprob = {}
	for _, s in ipairs(t.yslice_prob or {}) do sprob[s.ypos] = s.prob end
	local keep = {}
	for y = 0, sy - 1 do
		local p = sprob[y] or PROB_ALWAYS
		if p >= PROB_ALWAYS or r:next(1, PROB_ALWAYS) < p then keep[#keep + 1] = y end
	end
	local data = {}
	for z = 0, sz - 1 do
		for _, y in ipairs(keep) do
			for x = 0, sx - 1 do
				local n = t.data[z * sy * sx + y * sx + x + 1]
				local p = n.prob or PROB_ALWAYS
				local m = {name = n.name, param2 = n.param2, force_place = n.force_place}
				if p >= PROB_ALWAYS or r:next(1, PROB_ALWAYS) < p then
					m.prob = PROB_ALWAYS
				else
					m.prob = 0
				end
				data[#data + 1] = m
			end
		end
	end
	return {size = {x = sx, y = #keep, z = sz}, data = data}
end

-- The schematic of a decoration as a table, or nil.
local function schematic_table(def)
	local schem = def.deco_type == "schematic" and def.schematic
	if type(schem) == "string" then
		return core.read_schematic(schem, {write_yslice_prob = "all"})
	end
	return type(schem) == "table" and schem.data and schem or nil
end

-- A stable number for a decoration key (a name or a number).
local function key_seed(key)
	local h = 5381
	for i = 1, #key do h = (h * 33 + key:byte(i)) % 2147483647 end
	return h
end

-- Fixed variants of a decoration's schematic, each with `rep` as its
-- replacements: a list of handles.
local function schematic_variants(t, rep, key)
	-- (unnamed decorations: by registration order, not the random handle)
	local seed = key_seed(type(key) == "number"
		and tostring(geoform.registration_index(key, "decoration")) or key)
	if not has_probs(t) then
		return {core.register_schematic(table.copy(t), rep)}
	end
	local list = {}
	for v = 1, SCHEM_VARIANTS do
		list[v] = core.register_schematic(resolve_probs(t, (seed + v * 104729) % 2147483647), rep)
	end
	return list
end

-- (for feature mods that register copies of decorations' schematics)
geoform.schematic_table = schematic_table
geoform.schematic_variants = schematic_variants

core.register_on_mods_loaded(function()
	local handles, sizes = {}, {}
	for key, def in pairs(core.registered_decorations) do
		local t = schematic_table(def)
		if t then
			local list = schematic_variants(t, def.replacements, key)
			if list[1] then
				handles[tostring(key)] = list
				sizes[tostring(key)] = t.size
			end
		end
	end
	core.ipc_set("geoform:schematics", handles)
	core.ipc_set("geoform:schematic_sizes", sizes)
end)

-- Ores a game ties to biomes are placed everywhere under a Lua mapgen
-- (the engine only knows the biomes of its own mapgens). For most that
-- does little harm, but stratum ores in the ordinary stone (Minetest
-- Game's silver sandstone of the cold desert) would lay biome rock bands
-- under every biome, so those are left out. Strata in a biome's own rock
-- (desert sandstone in desert stone) stay where that rock is anyway.
core.register_on_mods_loaded(function()
	local stone = core.registered_aliases["mapgen_stone"] or "mapgen_stone"
	local function in_stone(def)
		local w = def.wherein
		if type(w) == "string" then w = {w} end
		for _, n in ipairs(w or {}) do
			if (core.registered_aliases[n] or n) == stone then return true end
		end
		return false
	end
	local keep, dropped = {}, {}
	for key, def in pairs(core.registered_ores) do
		local biomes = def.biomes
		local tied = biomes ~= nil and (type(biomes) ~= "table" or next(biomes) ~= nil)
		if def.ore_type == "stratum" and tied and in_stone(def) then
			dropped[#dropped + 1] = def.ore
		else
			keep[#keep + 1] = {key = key, def = def}
		end
	end
	if #dropped == 0 then return end
	-- re-register the rest in their original order (strata come first)
	geoform.sort_registered(keep, "ore")
	core.clear_registered_ores()
	for _, e in ipairs(keep) do core.register_ore(e.def) end
	core.log("action", ("[geoform] Left out %d biome stratum ore(s) in ordinary stone: %s")
		:format(#dropped, table.concat(dropped, ", ")))
end)

core.register_mapgen_script(modpath .. "/mapgen.lua")

----------------------------------------------------------------------------
-- Spawn on gentle dry land near the origin.
----------------------------------------------------------------------------

local PATCH = 64
local H, WS = {}, {}

local function search_patch(px, pz)
	G.generate_columns(px, pz, PATCH, PATCH, H, WS, nil, false)
	local sea = S.sea_level
	for z = 2, PATCH - 1 do
		for x = 2, PATCH - 1 do
			local i = (z - 1) * PATCH + x
			local h = H[i]
			if not WS[i] and h > sea + 3 and h < sea + 90
					and math.abs(H[i + 1] - H[i - 1]) < 3
					and math.abs(H[i + PATCH] - H[i - PATCH]) < 3 then
				return {x = px + x - 1, y = h + 2, z = pz + z - 1}
			end
		end
	end
end

local function find_spawn()
	load_G()
	local x, z, dx, dz = 0, 0, 0, -1
	for _ = 1, 4000 do
		local p = search_patch(x * PATCH - PATCH / 2, z * PATCH - PATCH / 2)
		if p then return p end
		if x == z or (x < 0 and x == -z) or (x > 0 and x == 1 - z) then
			dx, dz = -dz, dx
		end
		x, z = x + dx, z + dz
	end
	return {x = 0, y = S.sea_level + 30, z = 0}
end
geoform.find_spawn = find_spawn
geoform.grid = function()
	load_G()
	return G
end

-- The spawn search knows the ground height only: a tree trunk, rock
-- leaning out from a cliff or (for the fallback position) the terrain
-- itself can stand where the player lands. Once the area is generated,
-- move a player who has not left the spot up to the first two free nodes.
local UNSTICK_RANGE = 80

local function free(pos)
	local name = core.get_node(pos).name
	if name == "ignore" then return nil end
	local def = core.registered_nodes[name]
	return not def or (not def.walkable and (def.damage_per_second or 0) <= 0)
end

local function unstick(name, pos)
	local base = vector.round(pos)
	core.emerge_area(base, vector.offset(base, 0, UNSTICK_RANGE, 0), function(_, _, left)
		if left > 0 then return end
		local player = core.get_player_by_name(name)
		if not player or vector.distance(player:get_pos(), pos) > 2 then return end
		local p = vector.copy(base)
		for y = base.y, base.y + UNSTICK_RANGE do
			p.y = y
			local a = free(p)
			if a == nil then return end
			p.y = y + 1
			local b = free(p)
			if b == nil then return end
			if a and b then
				if y ~= base.y then
					player:set_pos({x = pos.x, y = y, z = pos.z})
				end
				return
			end
		end
	end)
end

local spawn_pos
local function place(player)
	if core.settings:get("static_spawnpoint") then return false end
	spawn_pos = spawn_pos or find_spawn()
	player:set_pos(spawn_pos)
	unstick(player:get_player_name(), spawn_pos)
	return true
end
core.register_on_newplayer(place)

loadfile(modpath .. "/findbiome.lua")({S = S, CONF = CONF, load_G = load_G, unstick = unstick})
core.register_on_respawnplayer(function(player)
	local beds = rawget(_G, "beds")
	if beds and beds.spawn and beds.spawn[player:get_player_name()] then
		return false
	end
	return place(player)
end)

dofile(modpath .. "/giants.lua")

