-- geoform: plate tectonics + river erosion map generator.
-- By DragonWrangler1. Based on mapgen_rivers by Gaël de Sailly (LGPLv3);
-- see README.md.

geoform = {}
tectonic_rivers = geoform -- (the mod's old name)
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
-- snapshot). Worlds made before the mod was renamed have them as
-- tectonic_rivers/ and tectonic_rivers.conf; those keep being used.
local function world_file(new, old)
	local f = io.open(worldpath .. "/" .. old .. (old:sub(-1) == "/" and "meta.json" or ""), "r")
	local fn = io.open(worldpath .. "/" .. new .. (new:sub(-1) == "/" and "meta.json" or ""), "r")
	if fn then fn:close() end
	if f then f:close() end
	if f and not fn then return worldpath .. "/" .. old end
	return worldpath .. "/" .. new
end
local datapath = world_file("geoform/", "tectonic_rivers/")
geoform.datapath = datapath

if core.get_mapgen_setting("mg_name") ~= "singlenode" then
	core.set_mapgen_setting("mg_name", "singlenode", true)
	core.log("warning", "[geoform] Mapgen set to singlenode")
end

----------------------------------------------------------------------------
-- Settings: global defaults, snapshotted per world on first use so that
-- changing them later cannot alter an existing world's geography.
----------------------------------------------------------------------------

local wconf = Settings(world_file("geoform.conf", "tectonic_rivers.conf"))
-- `frozen`: the world is older than this setting, so it keeps `default`
-- (the old behaviour) whatever minetest.conf says; otherwise a value set in
-- minetest.conf (e.g. from the settings menu) would change an old world.
local function setting(name, default, frozen)
	local v = wconf:get(name)
	if v == nil then
		if not frozen then v = CONF.get(name) end
		if v == nil then v = tostring(default) end
		wconf:set(name, v)
	end
	if type(default) == "number" then return tonumber(v) or default end
	if type(default) == "boolean" then return v == "true" end
	return v
end

-- Worlds made before the supercontinent layout keep the old one.
local older_world = wconf:get("grid_x_size") ~= nil and wconf:get("continent_layout") == nil
-- Worlds made before crags and the height limits keep their terrain.
local pre_crags = wconf:get("grid_x_size") ~= nil and wconf:get("crags") == nil
-- The first worlds with crags used the same crag layout in every world;
-- they keep it, so newly generated chunks match the old ones.
local crag_seeded = setting("crag_seeded", wconf:get("crags") == nil)
-- Timeline worlds: the world seed is the plate time (seed 0 = one
-- supercontinent, 1000 = furthest apart, in subcontinents, 2000 = gathered
-- into a new supercontinent, which then breaks up again, and so on; see
-- cycle_length). Everything else comes from the planet, which is the
-- seed's 12000-seed window: seeds 0-11999 are planet 0, 12000-23999
-- planet 1, and so on. Worlds made before this keep their seed-based
-- terrain.
local pre_timeline = wconf:get("grid_x_size") ~= nil and wconf:get("timeline") == nil
local pre_fast = wconf:get("grid_x_size") ~= nil and wconf:get("fast_pregen") == nil
local pre_basins = wconf:get("grid_x_size") ~= nil and wconf:get("basins") == nil
local pre_alpine = wconf:get("grid_x_size") ~= nil and wconf:get("alpine_snow") == nil
local pre_flat = wconf:get("grid_x_size") ~= nil and wconf:get("flat_rivers") == nil
local pre_westerlies = wconf:get("grid_x_size") ~= nil and wconf:get("westerlies") == nil
local pre_fall_rim = wconf:get("grid_x_size") ~= nil and wconf:get("fall_rim") == nil
local pre_biome_defaults = wconf:get("grid_x_size") ~= nil and wconf:get("biome_defaults") == nil
-- Worlds made before the 2000-seed plate cycle (and before heights were
-- left uncapped) keep the free-running history and the height caps.
local pre_cycle = wconf:get("grid_x_size") ~= nil and wconf:get("cycle_length") == nil
-- Worlds made before the planet came from the seed keep their planet
-- setting (written in their conf).
local pre_planet = wconf:get("grid_x_size") ~= nil and wconf:get("planet_from_seed") == nil
-- Worlds made before rock provinces have none (their grid has no rock map).
local pre_geology = wconf:get("grid_x_size") ~= nil and wconf:get("geology") == nil
local pre_wetlands = wconf:get("grid_x_size") ~= nil and wconf:get("wetlands") == nil
local pre_atolls = wconf:get("grid_x_size") ~= nil and wconf:get("atolls") == nil
-- Worlds made before the province ores keep the game's full scattered ores.
local pre_province_ores = wconf:get("grid_x_size") ~= nil and wconf:get("scattered_ore_share") == nil
local pre_mesas = wconf:get("grid_x_size") ~= nil and wconf:get("mesas") == nil
local pre_winding = wconf:get("grid_x_size") ~= nil and wconf:get("winding_slots") == nil
local pre_coast = wconf:get("grid_x_size") ~= nil and wconf:get("land_coast_climate") == nil
local pre_bcontrol = wconf:get("grid_x_size") ~= nil and wconf:get("biome_control") == nil
local function seed_time()
	local str = tostring(core.get_mapgen_setting("seed") or "0")
	local n = 0
	-- (huge seeds wrap after 1000 cycles)
	for d in str:gmatch("%d") do n = (n * 10 + tonumber(d)) % 2000000 end
	return n / 1000
end

local S = {
	sea_level = tonumber(core.get_mapgen_setting("water_level")) or 1,
	grid_x = setting("grid_x_size", 2062),
	grid_z = setting("grid_z_size", 2062),
	blocksize = setting("blocksize", 30),
	center = setting("center", true),
	vscale = setting("vertical_scale", 1.0),
	relief_scale = setting("relief_scale", 0.5),
	climate = setting("climate", true),
	canyons = setting("canyons", 1.0),
	plains = setting("plains", 0.0),
	relict_hills = setting("relict_hills", 0.0),
	wind_direction = setting("wind_direction", -1),
	heat_mean = setting("heat_mean", 50),
	heat_gradient = setting("heat_gradient", 80),
	-- cold at both the north and south edges, warm in the middle (older
	-- worlds: cold north, hot south)
	polar_climate = setting("polar_climate", not pre_fast, pre_fast),
	-- seas trapped between colliding continents become closed basins;
	-- lakes in dry country shrink to salt lakes or dry out
	basins = setting("basins", not pre_basins, pre_basins),
	lake_evaporation = setting("lake_evaporation", 3.0),
	-- some active volcanoes have lava running down their creek beds
	lava_creeks = setting("lava_creeks", not pre_basins, pre_basins),
	-- the highest summits are always snow, ice or bare rock
	alpine_snow = setting("alpine_snow", not pre_alpine, pre_alpine),
	-- pools in streams fill to their sill instead of being drained, so
	-- rivers stay flat across to their banks
	flat_rivers = setting("flat_rivers", not pre_flat, pre_flat),
	-- the wind always blows from the west; north of the equator moisture
	-- also comes from the south-west, south of it from the north-west
	westerlies = setting("westerlies", not pre_westerlies, pre_westerlies),
	-- gorge walls stop at the head of a waterfall: the ground beside the
	-- river above it keeps its height (older worlds: carved to a shelf)
	fall_rim = setting("fall_rim", not pre_fall_rim, pre_fall_rim),
	-- a biome that names no top, filler or riverbed node gets stone, as in
	-- the engine's own mapgens (older worlds: grass, dirt and sand)
	biome_defaults = setting("biome_defaults", not pre_biome_defaults, pre_biome_defaults),
	-- bedrock layers and ore veins that follow the plate history
	geology = setting("geology", not pre_geology, pre_geology),
	-- with geology, the share of the game's own scattered metal ores (and
	-- coal) that is kept, so the province veins decide where ore is
	scattered_ore_share = setting("scattered_ore_share", pre_province_ores and 1 or 0.25,
		pre_province_ores),
	-- river deltas, and marshes on floodplains, low coasts and deltas
	wetlands = setting("wetlands", not pre_wetlands, pre_wetlands),
	delta_share = setting("delta_share", 0.5),
	-- sunken volcanoes in warm seas become atolls
	atolls = setting("atolls", not pre_atolls, pre_atolls),
	atoll_heat = setting("atoll_heat", 62),
	-- flat-topped mesas and buttes with banded cliffs in hot deserts
	mesas = setting("mesas", not pre_mesas, pre_mesas),
	-- slot canyons that wind, pinch and widen, with undercut walls
	winding_slots = setting("winding_slots", not pre_winding, pre_winding),
	-- coasts and the shallow sea off them take the climate of the land
	land_coast_climate = setting("land_coast_climate", not pre_coast, pre_coast),
	-- geoform sets the height range of every biome (game limits made for
	-- the engine's low terrain no longer cut biomes off on hills)
	biome_control = setting("biome_control", not pre_bcontrol, pre_bcontrol),
	biome_highland_scale = setting("biome_highland_scale", 3),
	-- Minetest Game only: geoform's own biome set replaces the game's
	biome_palette = setting("biome_palette", false),
	-- plate cycle in seeds (0: free-running history)
	cycle_length = setting("cycle_length", pre_cycle and 0 or 2000, pre_cycle),
	plates = setting("plates", 40),
	continental_fraction = setting("continental_fraction", 0.45),
	timeline = setting("timeline", not pre_timeline, pre_timeline),
	planet_from_seed = setting("planet_from_seed", not pre_planet, pre_planet),
	planet = pre_planet and setting("planet", 0) or 0,
	plate_age = setting("plate_age", -1), -- plate time; -1: from the world seed
	continent_layout = setting("continent_layout", older_world and "scattered"
		or pre_timeline and "continents" or "history", older_world or pre_timeline),
	continents = setting("continents", 0),
	islands = setting("islands", 1.0),
	-- Off for older worlds, so regenerating them keeps their terrain.
	peak_cap = setting("peak_cap", pre_cycle and not older_world, older_world or pre_cycle),
	lake_max_area = setting("lake_max_area", older_world and 0 or 3.0, older_world),
	estuaries = setting("estuaries", not older_world, older_world),
	coastal_river_min = setting("coastal_river_min", older_world and 0 or 40000, older_world),
	-- physically based shaping (off in worlds made before it existed)
	glacial_erosion = setting("glacial_erosion", not pre_timeline, pre_timeline),
	landslides = setting("landslides", not pre_timeline, pre_timeline),
	lake_sediment = setting("lake_sediment", not pre_timeline, pre_timeline),
	ocean_compress = setting("ocean_compress", not pre_timeline, pre_timeline),
	-- faster pregeneration: rivers end at the open ocean (the old routing
	-- also traced them along the sea floor) and isostasy is worked out on
	-- a coarser grid. Off in worlds made before, so a rebuilt grid matches.
	fast_pregen = setting("fast_pregen", not pre_fast, pre_fast),
	crags = setting("crags", pre_crags and 0 or 1.0, pre_crags),
	crag_seeded = crag_seeded,
	max_height = setting("max_height", pre_crags and 0 or pre_cycle and 600 or 0,
		pre_crags or pre_cycle),
	max_depth = setting("max_depth", pre_crags and 0 or pre_timeline and 100 or 200,
		pre_crags or pre_timeline),
	hotspots = setting("hotspots", 12),
	erosion_K = setting("river_erosion_coef", 0.5),
	erosion_m = setting("river_erosion_power", 0.4),
	diffusion = setting("diffusive_erosion", 0.5),
	compensation_radius = setting("compensation_radius", 50),
	evol_time = setting("evol_time", 10),
	evol_time_step = setting("evol_time_step", 1),
	min_catchment = setting("min_catchment", 1200),
	river_widening_power = setting("river_widening_power", 0.5),
	riverbed_slope = setting("riverbed_slope", 0.4),
	distort = setting("distort", 0.45),
}
wconf:write()
if S.timeline then
	S.age = S.plate_age >= 0 and S.plate_age or seed_time()
	if S.planet_from_seed then
		-- each window of replayed history is a new planet (the window
		-- is history.lua's: 12000 seeds, rounded up to whole cycles)
		local cy = (S.cycle_length or 0) / 1000
		if cy > 0 then cy = math.max(cy, 0.5) end
		local win = cy > 0 and cy * math.ceil(12 / cy) or 12
		S.planet = math.floor(S.age / win + 1e-9)
		wconf:set("planet", tostring(S.planet)) -- (for tools/preview.py)
		wconf:write()
	end
	-- one fixed number seeds all the randomness (the planet), not the world seed
	S.noise_seed = (math.floor(S.planet) * 7919 + 104729) % 2147483647
	S.noise_offset = S.noise_seed % 1073741824
	core.log("action", ("[geoform] planet %d, plate time %.3f"):format(S.planet, S.age))
end
geoform.settings = S

----------------------------------------------------------------------------
-- Grid: load from the world folder, or pregenerate on first start.
----------------------------------------------------------------------------

local MAPS = {"dem", "lakes", "dirs", "rivers", "offset_x", "offset_y", "geo", "plate"}
-- Worlds made before the climate model have no climate maps.
local OPTIONAL_MAPS = {"heat", "humidity", "rain", "canyon", "wetup", "crag", "rock", "wet"}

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

-- Geoform's own biome set for Minetest Game (before biome control reads
-- the biomes).
core.register_on_mods_loaded(function()
	if not S.biome_palette then return end
	local PAL = dofile(modpath .. "/palette.lua")
	local ok, why = PAL.applies()
	if not ok then
		core.log("warning", "[geoform] Biome palette not used: " .. why)
		return
	end
	PAL.apply(S.sea_level)
	-- feature mods (geoform_autumn) that need the palette check this
	geoform.palette_applied = true
	core.log("action", "[geoform] Biome palette: Minetest Game's biomes replaced")
end)

local BIO = dofile(modpath .. "/biomes.lua")
core.register_on_mods_loaded(function()
	if not S.biome_control then return end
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
-- Stages:
--   landscape  after the canyons, before deltas and wetlands. ctx: model
--              (the eroded grid), geo, heat (sea-level biome heat per cell,
--              may be nil), settings (geoform.settings), chill (altitude
--              chill per node of height), conf (global settings), log.
--              fn returns true if it changed the ground (the rivers are
--              then re-routed where it did).
local PREGEN_STEPS = {}
function geoform.register_pregen_step(name, stage, fn)
	PREGEN_STEPS[#PREGEN_STEPS + 1] = {name = name, stage = stage, fn = fn}
end

-- Runs a stage's steps (from pregenerate.lua); adds their names to ran.
function geoform.run_pregen_steps(stage, ctx, ran)
	for _, s in ipairs(PREGEN_STEPS) do
		if s.stage == stage and wconf:get_bool(s.name, true) then
			if s.fn(ctx) then ctx.model:reflow() end
			ran[#ran + 1] = s.name
		end
	end
end

core.register_on_mods_loaded(function()
	local maps, meta = load_grid()
	if maps then
		core.log("action", "[geoform] Loaded world grid")
		-- grid features enabled now but not in this grid, or the reverse
		if type(meta.features) == "string" then
			local built, now = {}, {}
			for n in meta.features:gmatch("[^,]+") do built[n] = true end
			for _, s in ipairs(PREGEN_STEPS) do
				now[s.name] = true
				if not built[s.name] then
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
		local pregenerate = dofile(modpath .. "/pregenerate.lua")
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

local G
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
	G = G or dofile(modpath .. "/grid.lua")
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
	G = G or dofile(modpath .. "/grid.lua")
	return G
end

local spawn_pos
local function place(player)
	if core.settings:get("static_spawnpoint") then return false end
	spawn_pos = spawn_pos or find_spawn()
	player:set_pos(spawn_pos)
	return true
end
core.register_on_newplayer(place)
core.register_on_respawnplayer(function(player)
	local beds = rawget(_G, "beds")
	if beds and beds.spawn and beds.spawn[player:get_player_name()] then
		return false
	end
	return place(player)
end)

-- World Map item (after the grid loader above, which it needs).
dofile(modpath .. "/worldmap.lua")
-- Mist and sound at waterfalls.
dofile(modpath .. "/falls.lua")
dofile(modpath .. "/giants.lua")
-- Earthquakes on seismic ground, and the springs they open.
dofile(modpath .. "/quakes.lua")
-- Cloud base above the hills, a third of the way up the tallest summit.
dofile(modpath .. "/clouds.lua")

-- With geology, ore follows the rock provinces: the game's own scattered
-- ores of the kinds the province veins place (coal and the metals) are
-- thinned to scattered_ore_share, so a few are found anywhere but the
-- rich ground is where the veins are.
local VEIN_ORES = {}
for _, n in ipairs({"coal", "iron", "copper", "tin", "gold", "mese", "diamond"}) do
	VEIN_ORES["default:stone_with_" .. n] = true
	VEIN_ORES["mcl_core:stone_with_" .. n] = true
end
VEIN_ORES["mcl_copper:stone_with_copper"] = true
VEIN_ORES["mcl_core:stone_with_redstone"] = true
VEIN_ORES["mcl_core:stone_with_lapis"] = true
core.register_on_mods_loaded(function()
	local share = S.scattered_ore_share
	if not S.geology or share >= 1 then return end
	local ores, n, keys = {}, 0, {}
	-- (in registration order: where ores overlap, the later one wins)
	for k in pairs(core.registered_ores) do keys[#keys + 1] = {key = k} end
	geoform.sort_registered(keys, "ore")
	for _, e in ipairs(keys) do
		local d = table.copy(core.registered_ores[e.key])
		if VEIN_ORES[d.ore] and (d.ore_type == "scatter" or d.ore_type == "blob")
				and d.clust_scarcity then
			if share <= 0 then d = nil
			else d.clust_scarcity = math.floor(d.clust_scarcity / share) end
			n = n + 1
		end
		if d then ores[#ores + 1] = d end
	end
	if n == 0 then return end
	core.clear_registered_ores()
	for _, d in ipairs(ores) do core.register_ore(d) end
	core.log("action", ("[geoform] Province ores: %d of the game's scattered ores thinned to %d%%")
		:format(n, math.floor(share * 100 + 0.5)))
end)
