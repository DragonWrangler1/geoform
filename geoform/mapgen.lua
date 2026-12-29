-- geoform/mapgen.lua
-- (Fill pipeline shared with the geoform mod.)
-- Runs inside the mapgen environment (one Lua state per emerge thread), so
-- chunks are generated in parallel and never block the server step.
--
-- Performance notes
--  * All noise is computed in C++ (ValueNoiseMap) into reused buffers.
--  * Per-chunk allocations are avoided: every array below is reused.
--  * Chunks that are entirely above ground and water return immediately
--    without touching the VoxelManip (no set_data, no lighting pass).
--  * 3D noise is only used for caves, and only for chunks that actually
--    contain ground.
--  * Biome and decoration lookups use flat arrays and precomputed lists.

local modpath = core.ipc_get("geoform:modpath")
local T = dofile(modpath .. "/grid.lua")
local CONF = dofile(modpath .. "/conf.lua")
local band = bit.band

local abs, floor, ceil, max, min, sin = math.abs, math.floor, math.ceil, math.max, math.min, math.sin
local SEA = T.sea
local NOWATER = -1e9

local function num(name, default)
	return CONF.num(name, default)
end

local CAVES      = CONF.get_bool("caves", true)
local CAVE_T     = num("cave_threshold", 0.012)
local TUNNEL_T   = num("tunnel_threshold", 0.004)
-- Big caves open up between these depths below the surface; above them
-- only the small tunnels exist.
local CAVE_D0, CAVE_D1 = 20, 60
-- Tunnels run from the surface down to TUN_D0 and fade out by TUN_D1,
-- where they join the big caves.
local TUN_D0, TUN_D1 = 80, 110
local CAVE_DI, TUN_DI = 1 / (CAVE_D1 - CAVE_D0), 1 / (TUN_D1 - TUN_D0)
-- Rock left between caves and water: below lakes/rivers/sea, beside them,
-- and around river banks (scaled by distance to the bank, in nodes).
local WET_ROOF, WET_SIDE, BANK_ROOF, BANK_DIST = 10, 4, 12, 14
-- Overhangs: on steep ground the surface is looked up at a position shifted
-- sideways by 3D noise, up to OH_D nodes. The shift changes with height, so
-- cliff faces lean out, get undercut and form ledges. The noise is smooth
-- (shift changes < 1 node per node), so nothing comes loose and floats.
local OVERHANGS  = CONF.get_bool("overhangs", true)
local OH_D       = num("overhang_depth", 7)
local OH_R       = OVERHANGS and ceil(OH_D) or 0 -- largest shift used
local OH_S0, OH_S1 = 0.6, 1.6 -- slope range over which they fade in
local BD = OH_R + 1          -- border of the column arrays
local CHILL      = num("altitude_chill", 0.06) / T.vscale
-- Mountain climate scaled to the world's heights: with the tallest
-- summits (600) as Everest, a node is about 15 m, and the air cools about
-- 6.5 C per km. So biomes cool 0.24 heat per node: on the equator the
-- snowline is near 290 nodes (about 4300 m), on temperate mountains near
-- 150, and summits above 400 are snow, ice or rock anywhere. (Worlds made
-- before this keep the old, gentler CHILL.)
local MSET = core.ipc_get("geoform:settings") or {}
if MSET.alpine_snow then
	CHILL = num("alpine_chill", 0.24) / T.vscale
end
local CLIFF      = num("cliff_slope", 1.4)
local DECORATE   = CONF.get_bool("decorations", true)
local PROFILE    = CONF.get_bool("profile", false)
local clock = core.get_us_time
local prof_n, prof_t, prof_sky = 0, 0, 0
local ST, tprev = {0, 0, 0, 0, 0, 0, 0, 0, 0}, 0
local ST_NAMES = {"columns", "climate", "cave noise", "fill", "decorations",
	"set_data", "ores", "schematics", "lighting"}
local function lap(k)
	local t = clock()
	ST[k] = ST[k] + (t - tprev)
	tprev = t
end

----------------------------------------------------------------------------
-- Content IDs
----------------------------------------------------------------------------

local aliases = core.registered_aliases
local function resolve(name)
	if type(name) ~= "string" or name == "" then return nil end
	local seen = 0
	while aliases[name] and seen < 8 do
		name = aliases[name]; seen = seen + 1
	end
	if name == "air" then return core.CONTENT_AIR end
	if core.registered_nodes[name] then
		return core.get_content_id(name)
	end
	return nil
end

local c_air    = core.CONTENT_AIR
local c_ignore = core.CONTENT_IGNORE
local c_stone  = resolve("mapgen_stone") or error("[geoform] game has no mapgen_stone alias")
local c_water  = resolve("mapgen_water_source") or error("[geoform] game has no mapgen_water_source alias")
local c_rwater = resolve("mapgen_river_water_source") or c_water
local c_dirt   = resolve("mapgen_dirt") or c_stone
local c_grass  = resolve("mapgen_dirt_with_grass") or c_dirt
local c_sand   = resolve("mapgen_sand") or c_dirt
local c_gravel = resolve("mapgen_gravel") or c_sand
local c_snowd  = resolve("mapgen_dirt_with_snow") or c_grass
local c_snow   = resolve("mapgen_snow")
local c_ice    = resolve("mapgen_ice")
local c_lava   = resolve("mapgen_lava_source") or resolve("default:lava_source")
-- Volcanic rock: first one the game has, else the biome's stone.
local c_volcanic
for _, n in ipairs({"mcl_blackstone:basalt", "everness:volcanic_rock",
		"default:basalt", "basalt:basalt", "darkage:basalt"}) do
	c_volcanic = c_volcanic or resolve(n)
end
local GEO_VOLCANIC, GEO_CONE, GEO_FLOW = T.GEO_VOLCANIC, T.GEO_CONE, T.GEO_FLOW
-- Fresh lava flows: dark volcanic rock, else obsidian, else stone.
local c_flow = c_volcanic or resolve("mapgen_obsidian") or resolve("default:obsidian")
local GEO, LAVA, RD = T.GEO, T.LAVA, T.RD

----------------------------------------------------------------------------
-- Biomes (game-registered, flattened to arrays for the hot loop)
----------------------------------------------------------------------------

local NB = 0
local B_id, B_heat, B_hum, B_ymin, B_ymax, B_w = {}, {}, {}, {}, {}, {}
local B_top, B_dtop, B_fill, B_dfill, B_stone = {}, {}, {}, {}, {}
local B_water, B_rwater, B_rbed, B_drbed, B_dust, B_wtop, B_dwtop = {}, {}, {}, {}, {}, {}, {}

-- A biome that names no top, filler or riverbed node is bare stone there,
-- as in the engine's own mapgens (MTG's tundra_highland: stone under
-- snow).
-- r: the range and climate biome control gave it (biomes.lua), if any
local function add_biome(id, d, r)
	NB = NB + 1
	local i = NB
	B_id[i] = id
	B_heat[i] = d.heat_point or 50
	B_hum[i] = d.humidity_point or 50
	B_ymin[i] = (d.min_pos and d.min_pos.y) or d.y_min or -31000
	B_ymax[i] = (d.max_pos and d.max_pos.y) or d.y_max or 31000
	if r then
		B_heat[i], B_hum[i], B_ymin[i], B_ymax[i] = r.heat, r.humidity, r.y_min, r.y_max
	end
	local w = r and r.weight or d.weight or 1
	B_w[i] = 1 / (w > 0 and w or 1)
	B_top[i] = resolve(d.node_top) or c_stone
	B_dtop[i] = d.depth_top or 1
	B_fill[i] = resolve(d.node_filler) or c_stone
	B_dfill[i] = d.depth_filler or 3
	B_stone[i] = resolve(d.node_stone) or c_stone
	B_water[i] = resolve(d.node_water) or c_water
	B_rwater[i] = resolve(d.node_river_water) or c_rwater
	B_rbed[i] = resolve(d.node_riverbed) or c_stone
	B_drbed[i] = d.depth_riverbed or 2
	B_dust[i] = resolve(d.node_dust) or false
	B_wtop[i] = resolve(d.node_water_top) or false
	B_dwtop[i] = d.depth_water_top or 0
end

do
	local RB = core.ipc_get("geoform:biomes")
	for _, d in pairs(core.registered_biomes) do
		local id = core.get_biome_id(d.name)
		local r = RB and RB[d.name]
		if id and not (r and r.off) then
			add_biome(id, d, r)
			if r and r.mesa_only then
				-- the mesas' biome: never picked by climate; its filler
				-- (Ethereal's baked clay) is the rock of the mesa walls
				B_ymin[NB], B_ymax[NB] = 1e9, -1e9
				if B_stone[NB] == c_stone then B_stone[NB] = B_fill[NB] end
				T.MESA_B = NB
			end
		end
	end
	-- another biome taking a biome's climate on high ground
	for _, r in pairs(RB or {}) do
		local d = r.base and core.registered_biomes[r.base]
		local id = d and core.get_biome_id(r.base)
		if id then add_biome(id, d, r) end
	end
end

if NB == 0 then
	-- Game registers no biomes: provide a minimal realistic set ourselves.
	core.log("action", "[geoform] no biomes registered, using built-in fallback set")
	add_biome(-1, {y_max = SEA + 1, heat_point = 50, humidity_point = 50,
		node_top = "mapgen_sand", node_filler = "mapgen_sand", depth_filler = 3})
	add_biome(-1, {y_min = SEA + 2, heat_point = 50, humidity_point = 50,
		node_top = "mapgen_dirt_with_grass", node_filler = "mapgen_dirt", depth_filler = 3})
	add_biome(-1, {y_min = SEA + 2, heat_point = 0, humidity_point = 50,
		node_top = "mapgen_dirt_with_snow", node_filler = "mapgen_dirt", depth_filler = 2,
		node_dust = c_snow and "mapgen_snow" or nil})
	if c_ice then
		add_biome(-1, {y_max = SEA + 1, heat_point = 0, humidity_point = 50,
			node_top = "mapgen_gravel", node_filler = "mapgen_gravel",
			node_water_top = "mapgen_ice", depth_water_top = 2})
	end
end

local function noiseparams(name, fallback)
	local np = core.get_mapgen_setting_noiseparams(name)
	return np or fallback
end
local function worldseed(np)
	local c = table.copy(np)
	c.seed = (c.seed or 0) + T.seed_offset
	return c
end
local np_heat = noiseparams("mg_biome_np_heat",
	{offset = 50, scale = 50, spread = {x = 1000, y = 1000, z = 1000}, seed = 5349, octaves = 3, persistence = 0.5})
local np_hum = noiseparams("mg_biome_np_humidity",
	{offset = 50, scale = 50, spread = {x = 1000, y = 1000, z = 1000}, seed = 842, octaves = 3, persistence = 0.5})
local np_heat_b = noiseparams("mg_biome_np_heat_blend",
	{offset = 0, scale = 1.5, spread = {x = 8, y = 8, z = 8}, seed = 13, octaves = 2, persistence = 1.0})
local np_hum_b = noiseparams("mg_biome_np_humidity_blend",
	{offset = 0, scale = 1.5, spread = {x = 8, y = 8, z = 8}, seed = 90003, octaves = 2, persistence = 1.0})

----------------------------------------------------------------------------
-- Decorations (biome-aware re-implementation; singlenode has no biome map,
-- so the engine's own decoration pass would ignore biome restrictions)
----------------------------------------------------------------------------

local DECOS = {}          -- array of compiled decorations
local DLIST = {}          -- biome index -> array of deco indices
local deco_noise = {}     -- deco index -> ValueNoiseMap (lazily)
local deco_nbuf = {}      -- deco index -> buffer
local deco_stamp = {}     -- deco index -> chunk stamp of buffer

local function to_list(v)
	if v == nil then return {} end
	if type(v) == "table" then return v end
	local out = {}
	for s in tostring(v):gmatch("[^,]+") do
		out[#out + 1] = s:match("^%s*(.-)%s*$")
	end
	return out
end

local function flagset(v)
	local set = {}
	if type(v) == "table" then
		for k, on in pairs(v) do
			if type(k) == "number" then set[on] = true elseif on then set[k] = true end
		end
	elseif type(v) == "string" then
		for _, f in ipairs(to_list(v)) do set[f] = true end
	end
	return set
end

local deco_ready = false
-- grass colour (palette index) per column, and the grass nodes coloured
-- that way (geoform_palette)
local TINT, TID = {}, {}
-- heat per column (biome palette), and the treeline settings
local HEATC, TREELINE = {}, {}

local function compile_decorations()
	deco_ready = true
	for _, n in ipairs(core.ipc_get("geoform:grass_tint") or {}) do
		if core.registered_nodes[n] then TID[core.get_content_id(n)] = true end
	end
	if not DECORATE then return end
	local handles = core.ipc_get("geoform:schematics") or {}
	local ssizes = core.ipc_get("geoform:schematic_sizes") or {}
	for k, v in pairs(core.ipc_get("geoform:treeline") or {}) do TREELINE[k] = v end
	-- biome control: decoration height limits follow the biomes'
	local RB, RBI, BIOC = core.ipc_get("geoform:biomes"), nil, nil
	if RB then
		BIOC = dofile(modpath .. "/biomes.lua")
		RBI = {}
		for name, r in pairs(RB) do
			local id = core.get_biome_id(name)
			if id then RBI[id] = r end
		end
	end

	-- node names and "group:name" entries (Mineclonia's trees grow on
	-- group:grass_block_no_snow) to a set of content ids
	local group_ids = {}
	local function add_ids(set, list)
		for _, n in ipairs(to_list(list)) do
			local g = type(n) == "string" and n:match("^group:(.+)$")
			if g then
				if not group_ids[g] then
					local ids = {}
					for name, nd in pairs(core.registered_nodes) do
						if (nd.groups or {})[g] and nd.groups[g] ~= 0 then
							ids[#ids + 1] = core.get_content_id(name)
						end
					end
					group_ids[g] = ids
				end
				for _, id in ipairs(group_ids[g]) do set[id] = true end
			else
				local id = resolve(n)
				if id then set[id] = true end
			end
		end
	end

	local entries = {}
	for key, d in pairs(core.registered_decorations) do
		-- registration order (a handle's low 18 bits, XOR the engine's salt;
		-- the bits above are a random uid)
		local id = type(key) == "number" and bit.band(bit.bxor(key, 0x00585e6f), 0x3FFFF)
			or core.get_decoration_id(key) or 1e9
		entries[#entries + 1] = {id = id, key = key, def = d}
	end
	table.sort(entries, function(a, b) return a.id < b.id end)

	for _, e in ipairs(entries) do
		local d = e.def
		local flags = flagset(d.flags)
		local c = {
			ymin = d.y_min or -31000, ymax = d.y_max or 31000,
			fill = d.fill_ratio or 0.02,
			np = d.noise_params,
			sidelen = d.sidelen or 8,
			force = flags.force_placement or false,
			liquid = flags.liquid_surface or false,
			place_on = {},
		}
		if flags.all_ceilings and not flags.all_floors then
			c = nil -- ceiling decorations are cave content; skip
		end
		if c then
			add_ids(c.place_on, d.place_on)
			if d.spawn_by and (d.num_spawn_by or -1) >= 0 then
				c.spawn_by = {}
				add_ids(c.spawn_by, d.spawn_by)
				c.num_spawn_by = d.num_spawn_by
				c.check_offset = d.check_offset or -1
			end
			if d.deco_type == "simple" then
				c.simple = true
				c.nodes = {}
				for _, n in ipairs(to_list(d.decoration)) do
					local id = resolve(n)
					if id then c.nodes[#c.nodes + 1] = id end
				end
				c.height = d.height or 1
				c.hmax = max(d.height_max or 0, c.height)
				c.offset = d.place_offset_y or 0
				-- a liquid sunk into the ground (Ethereal's lava pits) is
				-- only placed where the ground holds it on all four sides
				if c.offset < 0 then
					for _, n in ipairs(to_list(d.decoration)) do
						local nd = core.registered_nodes[aliases[n] or n]
						if nd and nd.liquidtype == "source" then c.pit = true end
					end
				end
				if d.param2 then
					c.p2 = d.param2
					c.p2max = max(d.param2_max or 0, d.param2)
				end
				if #c.nodes == 0 then c = nil end
			elseif d.deco_type == "schematic" then
				-- fixed variants (init.lua); one is picked per tree by position
				c.schems = handles[tostring(e.key)]
				c.schem = c.schems and c.schems[1]
				local size = ssizes[tostring(e.key)]
				if size then
					c.sy = size.y
					c.sr = math.ceil(math.max(size.x, size.z) / 2)
				end
				c.rotation = d.rotation or "0"
				c.offset = d.place_offset_y or 0
				c.key = tostring(e.key)
				c.krumm = d.name == "geoform:krummholz"
				local f = {}
				if flags.place_center_x then f[#f + 1] = "place_center_x" end
				if flags.place_center_y then f[#f + 1] = "place_center_y" end
				if flags.place_center_z then f[#f + 1] = "place_center_z" end
				c.flags = table.concat(f, ",")
				-- a schematic holding liquid (Ethereal's lava craters)
				if type(d.schematic) == "table" then
					for _, n in ipairs(d.schematic.data or {}) do
						local nd = n.name and core.registered_nodes[aliases[n.name] or n.name]
						if nd and nd.liquidtype == "source" then c.pit = true end
					end
				end
				if not c.schem then c = nil end
			else
				c = nil -- lsystem etc. unsupported
			end
		end
		if c and next(c.place_on) then
			local idx = #DECOS + 1
			DECOS[idx] = c
			-- biome restriction
			local blist = to_list(d.biomes)
			if RBI then
				local ents = {}
				for _, b in ipairs(blist) do
					local r = RBI[type(b) == "number" and b or core.get_biome_id(b) or -1]
					if r then ents[#ents + 1] = r end
				end
				c.ymin, c.ymax = BIOC.deco_range(c.ymin, c.ymax, ents, SEA, MSET.biome_highland_scale or 3)
			end
			if #blist == 0 then
				c.all_biomes = true
			else
				c.biomes = {}
				for _, b in ipairs(blist) do
					local bid = type(b) == "number" and b or core.get_biome_id(b)
					if bid then c.biomes[bid] = true end
				end
			end
		end
	end

	for bi = 1, NB do
		local list = {}
		for j, c in ipairs(DECOS) do
			if c.all_biomes or c.biomes[B_id[bi]] then list[#list + 1] = j end
		end
		DLIST[bi] = list
	end
	core.log("action", ("[geoform] mapgen thread ready: %d biomes, %d decorations")
		:format(NB, #DECOS))
end

----------------------------------------------------------------------------
-- Per-thread reusable state
----------------------------------------------------------------------------

local nsize_x, nsize_z
local col_key, col_top_max, col_top_min, col_water_max
local heatmap, hummap, heatb, humb
local hbuf, mbuf, hbbuf, mbbuf = {}, {}, {}, {}
local cheat, chum = {}, {}
-- With a climate model, the engine's heat/humidity noise only adds local
-- variation around the computed climate (this share of its swing).
local CLIMATE_LOCAL = num("climate_local_variation", 0.15)
local has_climate
local cave_maps, cave_sx, cbuf1, cbuf2, tbuf1, tbuf2 = {}, nil, {}, {}, {}, {}
-- Per bordered column: highest y a cave may reach, and (wet columns only)
-- the bed height that neighbouring caves must stay below.
local CAP, WBED = {}, {}
-- Overhangs, per chunk column: strength (0 = none), and the y range the
-- shifted surface can reach. Window min/max rows are scratch.
local OW, OLO, OHI, RMIN, RMAX = {}, {}, {}, {}, {}
local col_oh_max, col_oh_any = -1e9, false
-- which surface features reach into this column of chunks
local COLF = {slot = false}
local warp_maps, warp_sx, wbuf1, wbuf2 = nil, nil, {}, {}
local added = {} -- data indices of overhang rock placed in this chunk

local H, WS, MM = {}, {}, {}      -- bordered column arrays

-- Grass is greener beside lakes and rivers: moisture added to the grass
-- colour of each column, falling off over SHORE_R nodes from fresh water
-- (a distance field over the bordered columns, so it matches across
-- chunk edges). Only the grass colour changes, not the biome.
local SHORE_R, SHORE_WET = BD, 30
-- Slopes facing the prevailing wind (meta.wind_from) are wetter and lee
-- slopes drier, by the rise of the ground BD nodes up and down wind: the
-- climate model's rain shadows at the scale of single hills.
local OROG_K, OROG_MAX = 50, 14
local WIND = {}
local function load_wind()
	WIND.loaded = true
	local meta = core.ipc_get("geoform:meta")
	local from = meta and tonumber(meta.wind_from)
	if from then
		local a = math.rad(from)
		-- offsets to sample up and down wind (the direction the air moves)
		WIND.ox = math.floor(-math.sin(a) * BD + 0.5)
		WIND.oz = math.floor(-math.cos(a) * BD + 0.5)
		local len = math.sqrt(WIND.ox * WIND.ox + WIND.oz * WIND.oz)
		if len > 0 then WIND.inv = 1 / (2 * len) else WIND.ox = nil end
	end
end
local DW, wdist = {}, {}
local function near_water(sx, sz, bx, bz)
	local n, big = bx * bz, 1e9
	for i = 1, n do
		local w = WS[i]
		wdist[i] = (w ~= NOWATER and floor(w) > floor(H[i])) and 0 or big
	end
	local d2 = 1.41
	for z = 2, bz do
		local row = (z - 1) * bx
		for x = 2, bx - 1 do
			local i = row + x
			local d = wdist[i]
			local e = wdist[i - 1] + 1; if e < d then d = e end
			e = wdist[i - bx] + 1; if e < d then d = e end
			e = wdist[i - bx - 1] + d2; if e < d then d = e end
			e = wdist[i - bx + 1] + d2; if e < d then d = e end
			wdist[i] = d
		end
	end
	for z = bz - 1, 1, -1 do
		local row = (z - 1) * bx
		for x = bx - 1, 2, -1 do
			local i = row + x
			local d = wdist[i]
			local e = wdist[i + 1] + 1; if e < d then d = e end
			e = wdist[i + bx] + 1; if e < d then d = e end
			e = wdist[i + bx + 1] + d2; if e < d then d = e end
			e = wdist[i + bx - 1] + d2; if e < d then d = e end
			wdist[i] = d
		end
	end
	if not WIND.loaded then load_wind() end
	local ox, oz, inv = WIND.ox, WIND.oz, WIND.inv
	local wo = ox and (oz * bx + ox)
	local ci = 0
	for z = 1, sz do
		local row = (z - 1 + BD) * bx + BD
		for x = 1, sx do
			ci = ci + 1
			local i = row + x
			local d = wdist[i]
			local m = d < SHORE_R and SHORE_WET * (1 - d / SHORE_R) or 0
			if wo then
				-- ground rising along the wind (windward) is wetter
				local g = (H[i + wo] - H[i - wo]) * inv * OROG_K
				m = m + (g > OROG_MAX and OROG_MAX or g < -OROG_MAX and -OROG_MAX or g)
			end
			DW[ci] = m
		end
	end
end
local TOP, BIO, WL, CARVED = {}, {}, {}, {}

local dbuf, p2buf, p2q = {}, {}, {}
local schem_q = {}
-- Trees at least this tall (schematic rows) that do not fit in the
-- generated area are reported to the main thread instead of left out.
local GIANT = 32
local GIANTS = {}
local ROT = {"0", "90", "180", "270"}

local SEEDF = T.noise_offset and (T.noise_offset % 100003 + 13.37) or
	(core.get_mapgen_setting("seed") or "0"):len() * 13.37 +
	(tonumber(core.get_mapgen_setting("seed")) or 0) % 100003
local function rnd(x, z, k)
	local v = sin(x * 12.9898 + z * 78.233 + k * 37.719 + SEEDF) * 43758.5453
	return v - floor(v)
end

-- Hooks for feature mods. Their mapgen scripts are loaded after this one
-- (they depend on geoform) and register here.
local tree_choice
local BEDROCK = {} -- .make: the bedrock provider (geoform_geology)
do
	local TREE_HOOKS = {}
	geoform = rawget(_G, "geoform") or {}
	geoform.mapgen = {
		-- rnd(a, b, k): 0..1, the same for the same arguments in every chunk
		rnd = rnd,
		-- fn(key, heat, x, z) is asked, in order, for each tree a decoration
		-- places (with the biome palette): key is the decoration's key as a
		-- string, heat the column's heat after the drop with altitude. It
		-- returns a schematic handle to place instead, or nil.
		register_tree_hook = function(fn) TREE_HOOKS[#TREE_HOOKS + 1] = fn end,
		-- fn(ctx) runs for each chunk reaching the surface, after the
		-- decorations and before the grass is coloured. ctx (reused, read
		-- only but for data): data (node ids, write to change), minp, maxp,
		-- emin, emax, ystride, zstride (index of x,y,z: (z - emin.z) *
		-- zstride + (y - emin.y) * ystride + (x - emin.x) + 1), sx, sz, and
		-- per column (index 1 .. sx*sz, x fastest): top (ground height),
		-- water (water level), heat (biome palette only, else nil); tinted:
		-- the content ids of the coloured grass.
		surface_passes = {},
		register_surface_pass = function(fn)
			local list = geoform.mapgen.surface_passes
			list[#list + 1] = fn
		end,
		-- the world grid (grid.lua) and the node resolver (aliases followed;
		-- nil for unknown nodes)
		grid = T,
		resolve = resolve,
		-- fn(ctx) runs whenever the mapgen works out a new set of column
		-- heights (once per column of chunks), before the terrain fill:
		-- it may lower or raise heights and water levels. ctx (reused): x0,
		-- z0 (the corner), bx, bz (size: the chunk plus a border of bd), bd,
		-- and per bordered column (index 1 .. bx*bz, x fastest): H (ground
		-- height), WS (water level, nowater where none), GEO (grid flags);
		-- nowater, sea.
		column_passes = {},
		register_column_pass = function(fn)
			local list = geoform.mapgen.column_passes
			list[#list + 1] = fn
		end,
		-- fn(ctx) runs for every chunk right after the decorations, in
		-- `order` (default 0; ties in registration order), before the ore
		-- veins and the surface passes. ctx (reused): data, minp, maxp,
		-- emin, emax, ystride, zstride, sx, sz, top and water (per column,
		-- as for the surface passes), carved (per column: true where a cave
		-- or canyon wall opened the ground), bx, bd and GEO (per bordered
		-- column, as for the column passes), top_max and water_max (highest
		-- ground and water in the chunk's columns).
		feature_passes = {},
		register_feature_pass = function(fn, order)
			local list = geoform.mapgen.feature_passes
			list[#list + 1] = {fn = fn, order = order or 0, n = #list}
			table.sort(list, function(a, b)
				if a.order ~= b.order then return a.order < b.order end
				return a.n < b.n
			end)
		end,
		-- make(G) returns fn(ctx), run inside the grid's column generation
		-- at a stage (see G.add_stream_pass); register it in the main environment too,
		-- with geoform.register_stream_pass, so the server's copy of the grid
		-- agrees.
		register_stream_pass = function(make, stage, order)
			T.add_stream_pass(make(T), stage, order)
		end,
		-- Bedrock layers and ore veins (geoform_geology). make(T, resolve,
		-- c_stone, c_volcanic, seedf, B_stone, B_top, B_fill) is called on
		-- the first chunk and returns nil or an object with PAL[biome][prov]
		-- and PLEN (bed palettes per rock province), MPAL and MPLEN (per
		-- biome, mesa beds), prepare(x0, z0, nx, nz, PROV, OFF) (per chunk
		-- column: province key and bed offset) and veins(data, emin,
		-- ystride, zstride, minp, maxp, ytop).
		register_bedrock = function(make)
			BEDROCK.make = make
		end,
	}

	-- Which schematic a tree decoration places at a column (biome palette):
	-- false where it thins out towards the treeline, else what the tree hooks
	-- choose, else true (one of its own variants).
	function tree_choice(c, ci, x, z)
		local heat = HEATC[ci]
		if not heat then return true end
		local tl = TREELINE
		if tl.lo then
			if c.krumm then
				-- krummholz: only in the band at the treeline, thickest mid-band
				local mid = (tl.klo + tl.khi) * 0.5
				local f = 1 - math.abs(heat - mid) / ((tl.khi - tl.klo) * 0.5)
				if f <= 0 or rnd(x, z, 63) > f then return false end
			elseif c.sy and c.sy >= tl.tall then
				local f = (heat - tl.lo) / (tl.hi - tl.lo)
				if f < 1 and rnd(x, z, 64) > f then return false end
			end
		end
		for i = 1, #TREE_HOOKS do
			local s = TREE_HOOKS[i](c.key, heat, x, z)
			if s then return s end
		end
		return true
	end
end

local chunk_stamp = 0

-- Waterfall reports for geoform_waterfalls (mapgen_features.lua).
local FEAT = dofile(modpath .. "/mapgen_features.lua")({
	H = H, WS = WS, GEO = GEO, BD = BD, SEA = SEA, NOWATER = NOWATER,
})

local GPROV, GOFF = {}, {}
local STONE1 = {c_stone}

-- Sliding-window (radius OH_R) min/max, van Herk/Gil-Werman, O(n).
-- nl lines of n elements: line l starts at s0 + (l-1)*lstep, elements step
-- by estep. Results go to the same index in dmin/dmax (either may be nil),
-- for the nmid elements after the first `border` (OH_R < border).
local SA, GX, HX, GN, HN = {}, {}, {}, {}, {}
local RMIN2, RMAX2 = {}, {}
local function sliding(src, s0, lstep, estep, nl, n, border, nmid, dmin, dmax)
	local w = 2 * OH_R + 1
	for l = 1, nl do
		local base = s0 + (l - 1) * lstep
		local k = base
		for i = 1, n do SA[i] = src[k]; k = k + estep end
		local gx, gn
		for i = 1, n do
			local v = SA[i]
			if (i - 1) % w == 0 then gx, gn = v, v
			else
				if v > gx then gx = v end
				if v < gn then gn = v end
			end
			GX[i], GN[i] = gx, gn
		end
		local hx, hn
		for i = n, 1, -1 do
			local v = SA[i]
			if i == n or i % w == 0 then hx, hn = v, v
			else
				if v > hx then hx = v end
				if v < hn then hn = v end
			end
			HX[i], HN[i] = hx, hn
		end
		k = base + border * estep
		for i = border + 1, border + nmid do
			local a, b = i - OH_R, i + OH_R
			if dmax then
				local x1, x2 = HX[a], GX[b]
				dmax[k] = x1 > x2 and x1 or x2
			end
			if dmin then
				local m1, m2 = HN[a], GN[b]
				dmin[k] = m1 < m2 and m1 or m2
			end
			k = k + estep
		end
	end
end

-- Overhang strength and reach for each chunk column (see OH_D).
-- Distance (nodes, chamfer) from each bordered column to the nearest river
-- or lake column. The overhang warp fades out towards water, so the ground
-- around a creek stays where its channel was carved: no water standing
-- out of a bank, and none spilling over one.
local DWT = {}
local function water_distance(bx, bz)
	local INF = 1e9
	for j = 1, bx * bz do
		local w = WS[j]
		DWT[j] = (w ~= NOWATER and floor(w) > floor(H[j])) and 0 or INF
	end
	local d1, d2 = 1, 1.4142
	for z = 0, bz - 1 do
		local r = z * bx
		for x = 0, bx - 1 do
			local j = r + x + 1
			local d = DWT[j]
			if d > 0 then
				if x > 0 and DWT[j - 1] + d1 < d then d = DWT[j - 1] + d1 end
				if z > 0 then
					local u = j - bx
					if DWT[u] + d1 < d then d = DWT[u] + d1 end
					if x > 0 and DWT[u - 1] + d2 < d then d = DWT[u - 1] + d2 end
					if x < bx - 1 and DWT[u + 1] + d2 < d then d = DWT[u + 1] + d2 end
				end
				DWT[j] = d
			end
		end
	end
	for z = bz - 1, 0, -1 do
		local r = z * bx
		for x = bx - 1, 0, -1 do
			local j = r + x + 1
			local d = DWT[j]
			if d > 0 then
				if x < bx - 1 and DWT[j + 1] + d1 < d then d = DWT[j + 1] + d1 end
				if z < bz - 1 then
					local u = j + bx
					if DWT[u] + d1 < d then d = DWT[u] + d1 end
					if x > 0 and DWT[u - 1] + d2 < d then d = DWT[u - 1] + d2 end
					if x < bx - 1 and DWT[u + 1] + d2 < d then d = DWT[u + 1] + d2 end
				end
				DWT[j] = d
			end
		end
	end
end

local function overhang_prepass(sx, sz, bx, bz)
	local any, ohmax = false, -1e9
	water_distance(bx, bz)
	-- Min/max of the surface within OH_R of each chunk column: separable
	-- sliding window, along x into RMIN/RMAX, then along z.
	sliding(H, 1, bx, 1, bz, bx, BD, sx, RMIN, RMAX)
	sliding(RMAX, BD + 1, 1, bx, sx, bz, BD, sz, nil, RMAX2)
	sliding(RMIN, BD + 1, 1, bx, sx, bz, BD, sz, RMIN2, nil)
	local inv = 1 / (2 * OH_R)
	local c = 0
	for zz = BD + 1, BD + sz do
		for xx = BD + 1, BD + sx do
			c = c + 1
			local j = (zz - 1) * bx + xx
			local lo, hi = RMIN2[j], RMAX2[j]
			-- strength from the local relief (about the slope)
			local f = ((hi - lo) * inv - OH_S0) / (OH_S1 - OH_S0)
			local t = floor(H[j])
			local w = WS[j]
			local lv = LAVA[j]
			-- (none in or beside a winding slot: its walls are undercut on
			-- their own, and leaning rock would fill the narrow slot)
			local slot = COLF.slot and (band(GEO[j], 1024) ~= 0 or band(GEO[j - 1], 1024) ~= 0
				or band(GEO[j + 1], 1024) ~= 0 or band(GEO[j - bx], 1024) ~= 0
				or band(GEO[j + bx], 1024) ~= 0)
			if f <= 0 or (t < SEA and band(GEO[j], 128) == 0) or (w ~= NOWATER and floor(w) > t)
					or (lv and lv > t) or slot then
				OW[c] = 0
			else
				if f > 1 then f = 1 end
				-- fade out near water; BD is the border, so chunks agree
				local wd = (DWT[j] - 1.5) / (BD - 1.5)
				if wd < 0 then wd = 0 elseif wd > 1 then wd = 1 end
				OW[c] = f * f * (3 - 2 * f) * OH_D * wd * wd * (3 - 2 * wd)
				OLO[c], OHI[c] = floor(lo), floor(hi)
				any = true
				if hi > ohmax then ohmax = floor(hi) end
			end
		end
	end
	return any, ohmax
end

-- Highest y air may reach per bordered column, and the bed level wet
-- columns impose on their neighbours.
local function compute_caps(nb)
	for j = 1, nb do
		local t = floor(H[j])
		local w = WS[j]
		local wl = (t < SEA and band(GEO[j], 128) == 0) and SEA or t
		if w ~= NOWATER and floor(w) > wl then wl = floor(w) end
		local lv = LAVA[j]
		if lv and lv > wl then wl = lv end
		if wl > t then
			CAP[j], WBED[j] = t - WET_ROOF, t - WET_SIDE
		else
			local rd = RD[j]
			CAP[j] = rd < BANK_DIST
				and t - floor(BANK_ROOF * (1 - rd / BANK_DIST)) or t
			WBED[j] = 1e9
		end
	end
end

-- Winding slot canyon walls (see generate). For a wall column: the y range
-- undercut (cut where slot_open says so). For a slot column: the y range of
-- rock leaning out from the rim over it, in patches. 1, 0 for none. bi: the
-- column in the bordered arrays (WBED must be filled: compute_caps).
local function slot_undercut(bi, bx, top, inslot, x, z)
	if inslot then
		if sin(x * 0.37 + z * 0.29) + sin(x * 0.13 - z * 0.41) < 0.6 then return 1, 0 end
		local wt = -1e9
		for _, k in ipairs({bi - 1, bi + 1, bi - bx, bi + bx}) do
			if band(GEO[k], 1024) == 0 and H[k] > wt then wt = floor(H[k]) end
		end
		-- (two nodes below the rim, under its sand)
		if wt - top < 10 then return 1, 0 end
		return wt - 3, wt - 2
	end
	-- (the cut stays below the bed of any wet neighbour; the cave ceiling
	-- is not used, as near streams it is lowered to keep river banks whole,
	-- which would leave fins standing along the dry wash)
	local fl, bd, cap = 1e9, 9, 1e9
	for dz = -1, 1 do
		for dx = -1, 1 do
			local k = bi + dx + dz * bx
			if WBED[k] < cap then cap = WBED[k] end
			if band(GEO[k], 512) ~= 0 then
				local d = dx * dx + dz * dz
				local hk = floor(H[k])
				if d < bd or (d == bd and hk < fl) then bd, fl = d, hk end
			end
		end
	end
	local depth = top - fl
	if bd > 2 or depth < 8 then return 1, 0 end
	-- share of the depth left standing above the cut: less beside the
	-- slot than at a corner of it
	local keep = bd == 1 and 0.3 or 0.55
	local lip = floor(depth * keep + 0.5)
	if lip < 3 then lip = 3 end
	local hi = top - lip
	if hi > cap then hi = cap end
	return fl + 1, hi
end

-- Whether an undercut slot wall is cut at y (lo: the bottom of its cut,
-- just above the slot floor): in bands, so the walls are fluted with ledges
-- a node or two thick. The bands are counted up from the floor, so the
-- columns of a wall share their ledges (no loose plates), and they wander
-- a little along the slot.
local function slot_open(x, y, z, lo)
	return sin((y - lo) * 0.7 + 0.8 * sin(x * 0.05 + z * 0.04)) > -0.55
end

local function warp_noise(minp, sx, sy, sz)
	if not warp_maps or warp_sx ~= sx then
		warp_sx = sx
		-- Sampled every 2 nodes on all axes (spreads halved): the shift
		-- is smooth and rounded to whole nodes anyway.
		local s3 = {x = sx / 2, y = sy / 2 + 1, z = sz / 2}
		warp_maps = {
			ValueNoiseMap({offset = 0, scale = 1,
				spread = {x = 16, y = 7, z = 16}, seed = 60811 + T.seed_offset,
				octaves = 2, persistence = 0.5, lacunarity = 2.0}, s3),
			ValueNoiseMap({offset = 0, scale = 1,
				spread = {x = 16, y = 7, z = 16}, seed = 28457 + T.seed_offset,
				octaves = 2, persistence = 0.5, lacunarity = 2.0}, s3),
		}
	end
	local p3 = {x = minp.x / 2, y = minp.y / 2, z = minp.z / 2}
	warp_maps[1]:get_3d_map_flat(p3, wbuf1)
	warp_maps[2]:get_3d_map_flat(p3, wbuf2)
end


----------------------------------------------------------------------------
-- Generation
----------------------------------------------------------------------------

-- Lua 5.1 (Luanti without LuaJIT) allows a function at most 60 upvalues.
-- generate() needs far more, so the values that never change after
-- loading are passed in this table and unpacked into locals per chunk.
local K = {
	BD = BD, worldseed = worldseed, np_heat = np_heat, np_hum = np_hum, np_heat_b = np_heat_b, np_hum_b = np_hum_b,
	T = T, H = H, WS = WS, MM = MM, NOWATER = NOWATER, floor = floor,
	max = max, SEA = SEA, OVERHANGS = OVERHANGS, overhang_prepass = overhang_prepass, PROFILE = PROFILE, lap = lap,
	hbuf = hbuf, mbuf = mbuf, hbbuf = hbbuf, mbbuf = mbbuf, cheat = cheat, chum = chum,
	CLIMATE_LOCAL = CLIMATE_LOCAL, CAVES = CAVES, min = min, ceil = ceil, cbuf1 = cbuf1, cbuf2 = cbuf2,
	TUN_D1 = TUN_D1, tbuf1 = tbuf1, tbuf2 = tbuf2, compute_caps = compute_caps, warp_noise = warp_noise, dbuf = dbuf,
	abs = abs, band = band, GEO = GEO, CHILL = CHILL, NB = NB, B_ymin = B_ymin,
	B_ymax = B_ymax, B_heat = B_heat, B_hum = B_hum, B_w = B_w, B_stone = B_stone, B_top = B_top,
	B_fill = B_fill, B_dtop = B_dtop, B_dfill = B_dfill, c_volcanic = c_volcanic, GEO_VOLCANIC = GEO_VOLCANIC, GEO_FLOW = GEO_FLOW,
	c_flow = c_flow, GEO_CONE = GEO_CONE, c_gravel = c_gravel, c_lava = c_lava, LAVA = LAVA, B_rbed = B_rbed,
	B_drbed = B_drbed, CLIFF = CLIFF, B_rwater = B_rwater, B_water = B_water, B_wtop = B_wtop, B_dwtop = B_dwtop,
	CAP = CAP, WBED = WBED, OW = OW, B_dust = B_dust, OLO = OLO, OHI = OHI,
	TOP = TOP, BIO = BIO, WL = WL, CARVED = CARVED, wbuf1 = wbuf1, wbuf2 = wbuf2,
	OH_R = OH_R, c_air = c_air, CAVE_D0 = CAVE_D0, CAVE_T = CAVE_T, CAVE_D1 = CAVE_D1, CAVE_DI = CAVE_DI,
	TUNNEL_T = TUNNEL_T, TUN_D0 = TUN_D0, TUN_DI = TUN_DI, added = added, c_ignore = c_ignore, DECORATE = DECORATE,
	DECOS = DECOS, DLIST = DLIST, deco_stamp = deco_stamp, deco_nbuf = deco_nbuf, rnd = rnd, p2q = p2q,
	schem_q = schem_q, p2buf = p2buf, GPROV = GPROV, GOFF = GOFF, STONE1 = STONE1,
	FEAT = FEAT, COLF = COLF, slot_undercut = slot_undercut, slot_open = slot_open,
	c_sand = c_sand, TINT = TINT, TID = TID, near_water = near_water, DW = DW,
	HEATC = HEATC, tree_choice = tree_choice,
	-- Tree wood (group tree): tree schematics force it into place, roots
	-- two rows into the ground included, so it can reach into a
	-- neighbouring chunk. The terrain fill leaves it where it finds it, so
	-- roots crossing a chunk edge are there whichever chunk is made first.
	WOOD = (function()
		local w = {}
		for name, def in pairs(core.registered_nodes) do
			if def.groups and (def.groups.tree or 0) > 0 then w[core.get_content_id(name)] = true end
		end
		return w
	end)(),
	surface_passes = geoform.mapgen.surface_passes, sctx = {},
	column_passes = geoform.mapgen.column_passes,
	cctx = {H = H, WS = WS, GEO = GEO, bd = BD, nowater = NOWATER, sea = SEA},
	feature_passes = geoform.mapgen.feature_passes,
	fctx = {top = TOP, water = WL, carved = CARVED, GEO = GEO, bd = BD},
}

-- Bedrock layers and ore veins (geoform_geology), built on the first chunk
-- once every feature mod's mapgen script has registered (nil in worlds
-- without rock provinces).
local function build_bedrock()
	BEDROCK.built = true
	local GEOL = BEDROCK.make and BEDROCK.make(T, resolve, c_stone, c_volcanic, SEEDF,
		B_stone, B_top, B_fill) or nil
	-- Beds of the mesa biome: its filler in the hard caprock beds, and the
	-- rocks of its own stratum ores (Ethereal's brown, grey and red clay) in
	-- turn in the soft beds between.
	if GEOL and T.MESA_B and T.MESA_BEDS then
		local mb, bands = T.MESA_B, {}
		local name
		for n in pairs(core.registered_biomes) do
			if core.get_biome_id(n) == B_id[mb] then name = n end
		end
		for _, o in pairs(core.registered_ores) do
			local bl = o.biomes
			if type(bl) == "string" then bl = {bl} end
			if o.ore_type == "stratum" and type(bl) == "table" then
				for _, b in ipairs(bl) do
					if b == name or b == B_id[mb] then
						local c = resolve(o.ore)
						if c then bands[#bands + 1] = c end
					end
				end
			end
		end
		local p, k = {}, 0
		for _, bed in ipairs(T.MESA_BEDS) do
			local c = B_fill[mb]
			if not bed[1] and #bands > 0 then
				k = k + 1
				c = bands[(k - 1) % #bands + 1]
			end
			for _ = 1, bed[2] do p[#p + 1] = c end
		end
		GEOL.MPAL[mb], GEOL.MPLEN[mb] = p, #p
	end
	K.GEOL = GEOL
end

-- Sheet, puff and vein ores can reach past the chunk into the one-block
-- shell around it, which belongs to the neighbouring chunks: whether such
-- an ore survives would depend on which chunk is generated first. When any
-- are registered, the shell is put back as it was before the ores, so each
-- chunk's ores stay its own. (Scatter, blob and stratum ores stay inside.)
do
	local obuf = {}
	K.ores_spill = (function()
		local spill = {sheet = true, puff = true, vein = true}
		for _, o in pairs(core.registered_ores) do
			if spill[o.ore_type] then return true end
		end
		return false
	end)()
	function K.keep_shell(vm, data, minp, maxp, emin, emax)
		local d = vm:get_data(obuf)
		local ystride = emax.x - emin.x + 1
		local zstride = ystride * (emax.y - emin.y + 1)
		local lo, hi = minp.x - emin.x, maxp.x - emin.x
		for z = emin.z, emax.z do
			local zin = z >= minp.z and z <= maxp.z
			for y = emin.y, emax.y do
				local row = (z - emin.z) * zstride + (y - emin.y) * ystride + 1
				if zin and y >= minp.y and y <= maxp.y then
					for j = row, row + lo - 1 do d[j] = data[j] end
					for j = row + hi + 1, row + ystride - 1 do d[j] = data[j] end
				else
					for j = row, row + ystride - 1 do d[j] = data[j] end
				end
			end
		end
		vm:set_data(d)
	end
end

-- Ores with a biome list (MTG's dirt blobs: only where dirt is the
-- surface) are placed everywhere here, since this mapgen has no engine
-- biome map. In bare-rock biomes, blob dirt showing at the surface (the
-- top 6 nodes of a column) is turned back into the biome's stone.
local function strip_blob_dirt(vm, minp, maxp)
	local n, any = (maxp.x - minp.x + 1) * (maxp.z - minp.z + 1), false
	for ci = 1, n do
		local b = BIO[ci]
		if b and B_top[b] == B_stone[b] and TOP[ci] >= minp.y - 1 and TOP[ci] - 6 <= maxp.y then
			any = true; break
		end
	end
	if not any then return end
	local data = vm:get_data(dbuf)
	local emin, emax = vm:get_emerged_area()
	local ystride = emax.x - emin.x + 1
	local zstride = ystride * (emax.y - emin.y + 1)
	local ci = 0
	for z = minp.z, maxp.z do
		for x = minp.x, maxp.x do
			ci = ci + 1
			local b = BIO[ci]
			if b and B_top[b] == B_stone[b] then
				local stone = B_stone[b]
				local top = TOP[ci]
				local ya, yb = top - 5, top
				if ya < minp.y then ya = minp.y end
				if yb > maxp.y then yb = maxp.y end
				local v = (z - emin.z) * zstride + (ya - emin.y) * ystride + (x - emin.x) + 1
				for _ = ya, yb do
					if data[v] == c_dirt then data[v] = stone end
					v = v + ystride
				end
			end
		end
	end
	vm:set_data(data)
end

local function generate(vm, minp, maxp)
	local BD, worldseed, np_heat, np_hum, np_heat_b, np_hum_b, T, H
		= K.BD, K.worldseed, K.np_heat, K.np_hum, K.np_heat_b, K.np_hum_b, K.T, K.H
	local WS, MM, NOWATER, floor, max, SEA, OVERHANGS, overhang_prepass
		= K.WS, K.MM, K.NOWATER, K.floor, K.max, K.SEA, K.OVERHANGS, K.overhang_prepass
	local PROFILE, lap, hbuf, mbuf, hbbuf, mbbuf, cheat, chum
		= K.PROFILE, K.lap, K.hbuf, K.mbuf, K.hbbuf, K.mbbuf, K.cheat, K.chum
	local CLIMATE_LOCAL, CAVES, min, ceil, cbuf1, cbuf2, TUN_D1, tbuf1
		= K.CLIMATE_LOCAL, K.CAVES, K.min, K.ceil, K.cbuf1, K.cbuf2, K.TUN_D1, K.tbuf1
	local tbuf2, compute_caps, warp_noise, dbuf, abs, band, GEO, CHILL
		= K.tbuf2, K.compute_caps, K.warp_noise, K.dbuf, K.abs, K.band, K.GEO, K.CHILL
	local NB, B_ymin, B_ymax, B_heat, B_hum, B_w, B_stone, B_top
		= K.NB, K.B_ymin, K.B_ymax, K.B_heat, K.B_hum, K.B_w, K.B_stone, K.B_top
	local B_fill, B_dtop, B_dfill, c_volcanic, GEO_VOLCANIC, GEO_FLOW, c_flow, GEO_CONE
		= K.B_fill, K.B_dtop, K.B_dfill, K.c_volcanic, K.GEO_VOLCANIC, K.GEO_FLOW, K.c_flow, K.GEO_CONE
	local c_gravel, c_lava, LAVA, B_rbed, B_drbed, CLIFF, B_rwater, B_water
		= K.c_gravel, K.c_lava, K.LAVA, K.B_rbed, K.B_drbed, K.CLIFF, K.B_rwater, K.B_water
	local B_wtop, B_dwtop, CAP, WBED, OW, B_dust, OLO, OHI
		= K.B_wtop, K.B_dwtop, K.CAP, K.WBED, K.OW, K.B_dust, K.OLO, K.OHI
	local TOP, BIO, WL, CARVED, wbuf1, wbuf2, OH_R, c_air
		= K.TOP, K.BIO, K.WL, K.CARVED, K.wbuf1, K.wbuf2, K.OH_R, K.c_air
	local CAVE_D0, CAVE_T, CAVE_D1, CAVE_DI, TUNNEL_T, TUN_D0, TUN_DI, added
		= K.CAVE_D0, K.CAVE_T, K.CAVE_D1, K.CAVE_DI, K.TUNNEL_T, K.TUN_D0, K.TUN_DI, K.added
	local c_ignore, DECORATE, DECOS, DLIST, deco_stamp, deco_nbuf, rnd, p2q
		= K.c_ignore, K.DECORATE, K.DECOS, K.DLIST, K.deco_stamp, K.deco_nbuf, K.rnd, K.p2q
	local schem_q, p2buf, GPROV, GOFF, STONE1
		= K.schem_q, K.p2buf, K.GPROV, K.GOFF, K.STONE1
	local GPAL, GPLEN = K.GEOL and K.GEOL.PAL, K.GEOL and K.GEOL.PLEN
	if not deco_ready then compile_decorations() end
	K.tinting = next(K.TID) ~= nil

	local sx, sy, sz = maxp.x - minp.x + 1, maxp.y - minp.y + 1, maxp.z - minp.z + 1
	local bx, bz = sx + 2 * BD, sz + 2 * BD

	if nsize_x ~= sx or nsize_z ~= sz then
		nsize_x, nsize_z = sx, sz
		local size = {x = sx, y = sz, z = 1}
		heatmap = ValueNoiseMap(worldseed(np_heat), size)
		hummap = ValueNoiseMap(worldseed(np_hum), size)
		heatb = ValueNoiseMap(worldseed(np_heat_b), size)
		humb = ValueNoiseMap(worldseed(np_hum_b), size)
		deco_noise = {}
		col_key = nil
	end

	-- 1. Column heights over the chunk plus a 1-node border (for slopes).
	-- Chunks stacked vertically share columns: reuse the last result.
	local key = minp.x .. "," .. minp.z
	if key ~= col_key then
		local hmin, hmax, wmax = T.generate_columns(minp.x - BD, minp.z - BD, bx, bz,
			H, WS, MM, NOWATER)
		col_key = key
		col_top_max, col_top_min = floor(hmax), floor(hmin)
		col_water_max = max(SEA, wmax)
		col_oh_max, col_oh_any = -1e9, false
		local COLF = K.COLF
		-- feature mods' column passes (geoform.mapgen.register_column_pass)
		local cps = K.column_passes
		if cps[1] then
			local ctx = K.cctx
			ctx.x0, ctx.z0, ctx.bx, ctx.bz = minp.x - BD, minp.z - BD, bx, bz
			for i = 1, #cps do cps[i](ctx) end
		end
		COLF.slot = false
		for j = 1, bx * bz do
			if band(GEO[j], 512) ~= 0 then COLF.slot = true; break end
		end
		if K.GEOL then K.GEOL.prepare(minp.x, minp.z, sx, sz, GPROV, GOFF) end
		if OVERHANGS then
			col_oh_any, col_oh_max = overhang_prepass(sx, sz, bx, bz)
		end
	end
	local top_max, top_min, water_max = col_top_max, col_top_min, col_water_max
	local oh_any = col_oh_any

	-- Nothing but sky here (allow +1 for dust, and overhanging rock).
	if minp.y > max(top_max, col_oh_max) + 1 and minp.y > floor(water_max) then
		return true
	end

	chunk_stamp = chunk_stamp + 1

	if PROFILE then lap(1) end
	-- 2. Climate and biome per column.
	local p2c = {x = minp.x, y = minp.z}
	heatmap:get_2d_map_flat(p2c, hbuf)
	hummap:get_2d_map_flat(p2c, mbuf)
	heatb:get_2d_map_flat(p2c, hbbuf)
	humb:get_2d_map_flat(p2c, mbbuf)
	if has_climate == nil then has_climate = T.has_climate() end
	if has_climate then
		T.climate(minp.x, minp.z, sx, sz, cheat, chum)
		local k = CLIMATE_LOCAL
		for i = 1, sx * sz do
			hbuf[i] = cheat[i] + (hbuf[i] - 50) * k
			mbuf[i] = chum[i] + (mbuf[i] - 50) * k
		end
	end

	if PROFILE then lap(2) end
	-- 3. Caves (3D noise only where there is ground in this chunk).
	-- Only the y-range that actually contains ground is evaluated, rounded
	-- up to 16 so a thread keeps at most a handful of map objects.
	local caves = CAVES and minp.y <= top_max
	local tunnels = false
	local cy = 0
	if caves then
		-- Sampled every 2 nodes vertically (spread.y halved), linearly
		-- interpolated in the fill loop: half the noise cost, same shapes.
		cy = min(sy, ceil((min(maxp.y, top_max) - minp.y + 1) / 16) * 16) / 2 + 1
		local maps = cave_maps[cy]
		if not maps or cave_sx ~= sx then
			if cave_sx ~= sx then cave_maps = {} end
			cave_sx = sx
			local s3 = {x = sx, y = cy, z = sz}
			maps = {
				ValueNoiseMap({offset = 0, scale = 1,
					spread = {x = 96, y = 24, z = 96}, seed = 52534 + T.seed_offset,
					octaves = 2, persistence = 0.5, lacunarity = 2.0}, s3),
				ValueNoiseMap({offset = 0, scale = 1,
					spread = {x = 96, y = 24, z = 96}, seed = 10325 + T.seed_offset,
					octaves = 2, persistence = 0.5, lacunarity = 2.0}, s3),
				-- Tunnels: a second, finer pair of the same kind. Closer to
				-- round in section (y spread nearer x/z) so they are walkable.
				ValueNoiseMap({offset = 0, scale = 1,
					spread = {x = 48, y = 18, z = 48}, seed = 71302 + T.seed_offset,
					octaves = 2, persistence = 0.4, lacunarity = 2.0}, s3),
				ValueNoiseMap({offset = 0, scale = 1,
					spread = {x = 48, y = 18, z = 48}, seed = 39114 + T.seed_offset,
					octaves = 2, persistence = 0.4, lacunarity = 2.0}, s3),
			}
			cave_maps[cy] = maps
		end
		local p3 = {x = minp.x, y = minp.y / 2, z = minp.z}
		maps[1]:get_3d_map_flat(p3, cbuf1)
		maps[2]:get_3d_map_flat(p3, cbuf2)
		-- Tunnel noise only where some column's surface is close enough.
		tunnels = maxp.y >= top_min - TUN_D1
		if tunnels then
			maps[3]:get_3d_map_flat(p3, tbuf1)
			maps[4]:get_3d_map_flat(p3, tbuf2)
		end
	end
	-- Ceiling per column for caves and undercuts, so no air touches water.
	local capok = (caves or oh_any) and minp.y <= top_max
	if capok then compute_caps(bx * bz) end
	-- Sideways-shift noise for overhangs, sampled every 2 nodes like caves.
	local warp = false
	if oh_any and minp.y <= col_oh_max then
		warp = true
		warp_noise(minp, sx, sy, sz)
	end

	if PROFILE then lap(3) end
	local data = vm:get_data(dbuf)
	local emin, emax = vm:get_emerged_area()
	local ystride = emax.x - emin.x + 1
	local zstride = ystride * (emax.y - emin.y + 1)
	local ex, ey, ez = emin.x, emin.y, emin.z
	local y0, y1 = minp.y, maxp.y
	local sxy = sx * cy
	local hsx = sx / 2
	local sxw = hsx * (sy / 2 + 1)

	if K.tinting then K.near_water(sx, sz, bx, bz) end

	-- 4. Terrain fill.
	local WOOD = K.WOOD
	local ci = 0
	local nadd = 0
	for z = minp.z, maxp.z do
		local brow = (z - minp.z + BD) * bx
		for x = minp.x, maxp.x do
			ci = ci + 1
			local bi = brow + (x - minp.x) + BD + 1
			local h = H[bi]
			local top = floor(h)
			local slope = max(abs(H[bi + 1] - H[bi - 1]), abs(H[bi + bx] - H[bi - bx])) * 0.5
			local ws = WS[bi]
			-- (the sea fills ground below sea level, except closed basins)
			local wl, river = (top < SEA and band(GEO[bi], 128) == 0) and SEA or top, false
			if ws ~= NOWATER then
				local rw = floor(ws)
				if rw > top then
					river = true
					if rw > wl then wl = rw end
				end
			end
			local wet = wl > top

			-- biome (nearest heat/humidity point, engine semantics + altitude chill)
			local g0 = GEO[bi]
			local heat = hbuf[ci] + hbbuf[ci]
			local ay = top - SEA - 20
			-- (a mesa keeps the climate of the flats it rose from)
			if T.MRISE then ay = ay - T.MRISE[bi] end
			if ay > 0 then
				heat = heat - ay * CHILL
			elseif top < SEA and band(g0, 128) ~= 0 then
				-- a closed basin below sea level is warmer still (the air
				-- sinking into it warms, as in Death Valley)
				heat = heat + (SEA - top) * CHILL
			end
			local hum = mbuf[ci] + mbbuf[ci]
			local b, bd = 1, 1e30
			for i = 1, NB do
				if top >= B_ymin[i] and top <= B_ymax[i] then
					local dh, dm = heat - B_heat[i], hum - B_hum[i]
					local d = (dh * dh + dm * dm) * B_w[i]
					if d < bd then bd = d; b = i end
				end
			end
			-- a mesa standing up out of the plain takes the mesa biome
			if T.MESA_B and T.MRISE and T.MRISE[bi] > 1 then b = T.MESA_B end

			local stone = B_stone[b]
			local ctop, cfill = B_top[b], B_fill[b]
			local dtop, dfill = B_dtop[b], B_dfill[b]
			-- Geology from the tectonic model.
			local g = GEO[bi]
			if g ~= 0 then
				if c_volcanic and band(g, GEO_VOLCANIC) ~= 0 then stone = c_volcanic end
				if band(g, GEO_FLOW) ~= 0 and not wet then
					-- young lava flow: a crust of dark rock, no soil
					ctop, cfill, dtop, dfill = c_flow or stone, stone, 2, 0
				elseif band(g, GEO_CONE) ~= 0 and not wet then
					-- volcano summit: ash and scoria, no soil
					ctop, cfill, dfill = c_gravel, stone, 0
				end
				if band(g, 32) ~= 0 then
					-- atoll: coral sand on the islets, reef flat and lagoon
					ctop, cfill, dtop, dfill = K.c_sand, K.c_sand, 1, 3
				end
				if band(g, 96) == 64 and not wet then
					-- moraine (not on a reef): the rubble a glacier dumped at its snout
					ctop, cfill, dtop, dfill = c_gravel, c_gravel, 1, 3
				end
			end
			local lava = c_lava and LAVA[bi]
			if lava and lava > wl then
				wl, wet, river = lava, true, false
			else
				lava = false
			end
			if river then
				ctop, cfill = B_rbed[b], B_rbed[b]
				dtop, dfill = 1, B_drbed[b] - 1
			elseif slope > CLIFF and not wet then
				-- Bare rock on cliffs; scree below steep faces.
				ctop, cfill, dfill = stone, stone, 0
			elseif slope > CLIFF * 0.6 or MM[bi] > 0.7 then
				dfill = dfill > 1 and 1 or dfill -- thin mountain soil
			end
			local soil_lo = top - dtop - dfill
			-- bedrock beds (volcanic rock keeps its own)
			-- (a single-entry palette, the stone, where nothing is layered)
			local pal, plen, poff = STONE1, 1, 0
			if GPAL and stone ~= c_volcanic then
				local pp = GPAL[b]
				if band(g, 256) ~= 0 and K.GEOL.MPAL[b] then
					-- mesa country: flat beds in step with the mesas
					pal, plen, poff = K.GEOL.MPAL[b], K.GEOL.MPLEN[b], 0
				elseif pp then
					local pv = GPROV[ci]
					pal, plen, poff = pp[pv], GPLEN[b][pv], GOFF[ci]
				else
					STONE1[1] = stone
				end
			else
				STONE1[1] = stone
			end
			local top_lo = top - dtop

			local water = (river and wl > SEA) and B_rwater[b] or B_water[b]
			local wtop, wtop_lo = B_wtop[b], wl - B_dwtop[b]
			if lava then water, wtop = c_lava, false end
			-- Highest y a cave may reach here: own cap, and WET_SIDE below the
			-- bed of any wet neighbour so water never sits next to cave air.
			local cave_cap = -1e9
			if capok then
				cave_cap = min(CAP[bi], WBED[bi - 1], WBED[bi + 1],
					WBED[bi - bx], WBED[bi - bx - 1], WBED[bi - bx + 1],
					WBED[bi + bx], WBED[bi + bx - 1], WBED[bi + bx + 1])
			end
			-- Caves and tunnels leave the top 2 nodes of overhang columns
			-- alone: rock may lean out over them from the chunk above.
			local ccap = cave_cap
			-- Winding slots: a wall column next to a slot floor is cut back
			-- from just above the floor to a lip below the rim (higher
			-- beside the slot than at its corners), so the slot is narrow
			-- at the rim and wider below, the walls fluted; kept below the
			-- bed of wet neighbours, so no air comes near water. Over a
			-- slot column the rim leans out in patches (slo..shi above top).
			local slo, shi = 1, 0
			if K.COLF.slot and capok and not wet then
				slo, shi = K.slot_undercut(bi, bx, top, band(g, 1024) ~= 0, x, z)
			end
			if col_oh_any and OW[ci] > 0 and ccap > top - 2 then ccap = top - 2 end

			local ylim = wl
			local dust = B_dust[b]
			if dust and not wet and slope < CLIFF then ylim = top + 1 end
			-- Overhang band for this column (none when wet or gentle).
			local ow = warp and OW[ci] or 0
			local olo, ohi = 0, -1
			if ow > 0 then
				olo, ohi = OLO[ci], OHI[ci]
				if ohi > ylim then ylim = ohi end
			end
			if shi > ylim then ylim = shi end
			if ylim > y1 then ylim = y1 end

			TOP[ci], BIO[ci], WL[ci], CARVED[ci] = top, b, wl, false
			if K.tinting then
				-- palette index: 32 steps of moisture (hot country needs
				-- more rain to stay green) by 8 of heat, dithered so the
				-- steps do not show as lines
				local hm = hum - (heat > 55 and (heat - 55) * 0.5 or 0) + K.DW[ci]
				local mb = floor((hm - 10) * 0.5 + rnd(z, x, 92) - 0.5)
				local hb = floor(heat * 0.08 + rnd(x, z, 91) - 0.5)
				mb = mb < 0 and 0 or mb > 31 and 31 or mb
				hb = hb < 0 and 0 or hb > 7 and 7 or hb
				local t = mb * 8 + hb
				K.TINT[ci] = t == 0 and 1 or t
				K.HEATC[ci] = heat
			end

			if ylim >= y0 then
				local vi = (z - ez) * zstride + (y0 - ey) * ystride + (x - ex) + 1
				local nc = (z - minp.z) * sxy + (x - minp.x) + 1
				local odd = (y0 % 2) == 1
				local nw = floor((z - minp.z) / 2) * sxw + floor((x - minp.x) / 2) + 1
				for y = y0, ylim do
					-- Overhangs: is the surface, shifted sideways, above y?
					local wsolid
					if y >= olo and y <= ohi then
						local a, c = wbuf1[nw], wbuf2[nw]
						if odd then
							a = (a + wbuf1[nw + hsx]) * 0.5
							c = (c + wbuf2[nw + hsx]) * 0.5
						end
						local rx, rz = floor(a * ow + 0.5), floor(c * ow + 0.5)
						if rx > OH_R then rx = OH_R elseif rx < -OH_R then rx = -OH_R end
						if rz > OH_R then rz = OH_R elseif rz < -OH_R then rz = -OH_R end
						-- 1-node dead band: only real differences change the
						-- ground, so slopes don't get single-node notches.
						local hs = H[bi + rx + rz * bx]
						if y > hs + 1 then wsolid = false
						elseif y <= hs - 1 then wsolid = true end
					end
					if y <= top then
						local node
						if y > top_lo then node = ctop
						elseif y > soil_lo then node = cfill
						else node = pal[(y + poff) % plen + 1] end
						if y >= slo and y <= shi and K.slot_open(x, y, z, slo) then
							node = c_air -- undercut slot canyon wall
						elseif wsolid == false and y <= cave_cap then
							node = c_air -- undercut
							if y == top then CARVED[ci] = true end
						elseif y <= ccap then
							local dep, carve = top - y, false
							if dep > CAVE_D0 then
								-- big caves, growing from nothing at CAVE_D0
								local tc = CAVE_T
								if dep < CAVE_D1 then
									local f = (dep - CAVE_D0) * CAVE_DI
									tc = tc * f * f * (3 - 2 * f)
								end
								local a, c = cbuf1[nc], cbuf2[nc]
								if odd then
									a = (a + cbuf1[nc + sx]) * 0.5
									c = (c + cbuf2[nc + sx]) * 0.5
								end
								carve = a * a + c * c < tc
							end
							if not carve and tunnels and dep < TUN_D1 then
								-- small tunnels, fading out where the caves take over
								local tt = TUNNEL_T
								if dep > TUN_D0 then tt = tt * (TUN_D1 - dep) * TUN_DI end
								local a, c = tbuf1[nc], tbuf2[nc]
								if odd then
									a = (a + tbuf1[nc + sx]) * 0.5
									c = (c + tbuf2[nc + sx]) * 0.5
								end
								carve = a * a + c * c < tt
							end
							if carve then
								node = c_air
								if y == top then CARVED[ci] = true end
							end
						end
						if not WOOD[data[vi]] then data[vi] = node end
					elseif y >= slo and y <= shi then
						data[vi] = pal[(y + poff) % plen + 1] -- rim leaning over a slot
					elseif wsolid then
						data[vi] = stone -- overhanging rock
						CARVED[ci] = true
						nadd = nadd + 1
						added[nadd] = vi
					elseif y <= wl then
						if wtop and y > wtop_lo then data[vi] = wtop else data[vi] = water end
					elseif dust and y == top + 1 and not CARVED[ci]
							and data[vi - ystride] ~= c_air then
						-- (the check below also catches ground carved
						-- away by the chunk under this one)
						data[vi] = dust
					end
					vi = vi + ystride
					if odd then nc = nc + sx; nw = nw + hsx end
					odd = not odd
				end
			end
			-- If the chunk above already exists, its bottom layer may hold
			-- overhang rock or dust resting on what we just carved.
			if y1 + 1 > top and y1 + 1 <= max(ohi, top + 1) and ylim == y1 then
				local v = (z - ez) * zstride + (y1 + 1 - ey) * ystride + (x - ex) + 1
				local c = data[v]
				if c ~= c_air and c ~= c_ignore and data[v - ystride] == c_air then
					if c == dust and y1 == top then
						data[v] = c_air
					elseif ow > 0 then
						nadd = nadd + 1
						added[nadd] = v
					end
				end
			end
		end
	end

	-- Drop rounding leftovers: overhang rock with nothing under it and at
	-- most one other face touching rock. Twice, to catch pairs.
	for _ = 1, 2 do
		for k = 1, nadd do
			local v = added[k]
			if data[v] ~= c_air and data[v - ystride] == c_air then
				local n = 0
				if data[v - 1] ~= c_air then n = n + 1 end
				if data[v + 1] ~= c_air then n = n + 1 end
				if data[v + ystride] ~= c_air then n = n + 1 end
				if data[v - zstride] ~= c_air then n = n + 1 end
				if data[v + zstride] ~= c_air then n = n + 1 end
				if n <= 1 then data[v] = c_air end
			end
		end
	end

	if PROFILE then lap(4) end
	-- 5. Decorations: simple ones written straight into data, schematics queued.
	local nq = 0
	local np2 = 0
	if DECORATE and #DECOS > 0 and minp.y <= top_max + 1 then
		ci = 0
		for z = minp.z, maxp.z do
			for x = minp.x, maxp.x do
				ci = ci + 1
				local list = DLIST[BIO[ci]]
				local top, wl = TOP[ci], WL[ci]
				if list and not CARVED[ci] and top >= y0 and top <= y1 then
					local colbase = (z - ez) * zstride + (x - ex) + 1
					for j = 1, #list do
						local di = list[j]
						local c = DECOS[di]
						local base_y = top
						if c.liquid then base_y = wl > top and wl or nil end
						if base_y and base_y >= c.ymin and base_y <= c.ymax then
							local vbase = colbase + (base_y - ey) * ystride
							-- (a root reaching in from a neighbouring chunk's
							-- tree counts as the ground it grows in, so it is
							-- the same whether that tree is there yet or not)
							local ground = data[vbase]
							if WOOD[ground] and not c.liquid then ground = B_top[BIO[ci]] end
							if c.place_on[ground] then
								local prob
								if c.np then
									-- Like the engine: one noise sample per
									-- sidelen x sidelen division of the chunk.
									local sl = c.sidelen
									if sx % sl ~= 0 or sz % sl ~= 0 then sl = 1 end
									local dx = sx / sl
									if deco_stamp[di] ~= chunk_stamp then
										local nm = deco_noise[di]
										if not nm then
											local p = worldseed(c.np)
											p.spread = {x = p.spread.x / sl, y = p.spread.y / sl,
												z = p.spread.z / sl}
											-- Octaves finer than one sample would alias
											-- anyway (and the engine rejects them).
											local lac = p.lacunarity or 2
											local sp = min(p.spread.x, p.spread.y)
											local o = p.octaves or 1
											while o > 1 and sp / lac ^ (o - 1) < 1 do o = o - 1 end
											p.octaves = o
											-- noise finer than one sample: one sample per cell
											if sp < 1 then
												p.spread = {x = max(p.spread.x, 1),
													y = max(p.spread.y, 1), z = max(p.spread.z, 1)}
											end
											nm = ValueNoiseMap(p, {x = dx, y = sz / sl, z = 1})
											deco_noise[di] = nm
											deco_nbuf[di] = {}
										end
										nm:get_2d_map_flat({x = (minp.x + sl * 0.5) / sl,
											y = (minp.z + sl * 0.5) / sl}, deco_nbuf[di])
										deco_stamp[di] = chunk_stamp
									end
									prob = deco_nbuf[di][floor((z - minp.z) / sl) * dx +
										floor((x - minp.x) / sl) + 1]
								else
									prob = c.fill
								end
								if prob > 0 and rnd(x, z, di) < prob then
									local ok = true
									-- spawn_by looks at the eight columns around;
									-- at the chunk edge some belong to a chunk
									-- that may not be made yet, so the answer
									-- would depend on the order: not placed there
									if c.spawn_by and (x == minp.x or x == maxp.x
											or z == minp.z or z == maxp.z) then
										ok = false
									elseif c.spawn_by then
										local cnt, sb = 0, c.spawn_by
										local v1 = vbase + ystride
										local v2 = v1 + c.check_offset * ystride
										for _, v in ipairs({v1, v2}) do
											if sb[data[v - 1]] then cnt = cnt + 1 end
											if sb[data[v + 1]] then cnt = cnt + 1 end
											if sb[data[v - zstride]] then cnt = cnt + 1 end
											if sb[data[v + zstride]] then cnt = cnt + 1 end
											if sb[data[v - zstride - 1]] then cnt = cnt + 1 end
											if sb[data[v - zstride + 1]] then cnt = cnt + 1 end
											if sb[data[v + zstride - 1]] then cnt = cnt + 1 end
											if sb[data[v + zstride + 1]] then cnt = cnt + 1 end
										end
										ok = cnt >= c.num_spawn_by
									end
									-- liquid decorations only on flat ground, where
									-- they cannot spill down a slope
									if ok and c.pit then
										local a = TOP[ci - (x - 3 < minp.x and 0 or 3)]
										local b = TOP[ci + (x + 3 > maxp.x and 0 or 3)]
										local e = TOP[ci - (z - 3 < minp.z and 0 or 3 * sx)]
										local f = TOP[ci + (z + 3 > maxp.z and 0 or 3 * sx)]
										ok = abs(a - top) <= 1 and abs(b - top) <= 1
											and abs(e - top) <= 1 and abs(f - top) <= 1
									end
									if ok and c.simple then
										local v = vbase + (1 + c.offset) * ystride
										local nodes = c.nodes
										local node = nodes[1]
										if #nodes > 1 then
											node = nodes[1 + floor(rnd(z, x, di) * #nodes)]
										end
										local hgt = c.height
										if c.hmax > hgt then
											hgt = hgt + floor(rnd(x + 7, z, di) * (c.hmax - hgt + 1))
										end
										if c.pit and (data[v - 1] == c_air or data[v + 1] == c_air
												or data[v - zstride] == c_air or data[v + zstride] == c_air) then
											hgt = 0
										end
										for _ = 1, hgt do
											if data[v] ~= c_air and not c.force then break end
											data[v] = node
											if c.p2 then
												np2 = np2 + 2
												p2q[np2 - 1] = v
												p2q[np2] = c.p2max > c.p2 and
													c.p2 + floor(rnd(x, z + 3, di) * (c.p2max - c.p2 + 1)) or c.p2
											end
											v = v + ystride
										end
									elseif ok and c.sy and K.tinting and K.tree_choice(c, ci, x, z) == false then
										-- thinned out towards the treeline (biome palette)
									elseif ok and c.sy and base_y + c.offset + c.sy > emax.y
											and not c.flags:find("place_center_y") then
										-- would stick out of the top of the generated
										-- area and be cut off: no tree here, but a
										-- giant is placed later from the main thread
										-- (giants.lua)
										if c.sy >= GIANT then
											GIANTS[#GIANTS + 1] = {x = x, y = base_y + 1 + c.offset,
												z = z, s = c.schems[1 + floor(rnd(x, z, 78) * #c.schems)],
												h = c.sy, r = c.sr or 8,
												force = c.force, flags = c.flags,
												rot = c.rotation == "random" and
													ROT[1 + floor(rnd(x, z, 77) * 4)] or c.rotation}
										end
									elseif ok then
										-- clear snow dust so the trunk can be placed
										local v = vbase + ystride
										if data[v] ~= c_air and B_dust[BIO[ci]] == data[v] then
											data[v] = c_air
										end
										nq = nq + 1
										local q = schem_q[nq]
										if not q then q = {pos = {}}; schem_q[nq] = q end
										q.pos.x, q.pos.y, q.pos.z = x, base_y + 1 + c.offset, z
										q.c = c
										-- variant and rotation by position, so the
										-- chunk comes out the same every time
										q.schem = K.tinting and K.tree_choice(c, ci, x, z)
										if q.schem == true or not q.schem then
											q.schem = c.schems[1 + floor(rnd(x, z, 78) * #c.schems)]
										end
										q.rot = c.rotation == "random" and
											ROT[1 + floor(rnd(x, z, 77) * 4)] or c.rotation
									end
								end
							end
						end
					end
				end
			end
		end
	end

	-- feature mods' feature passes (geoform.mapgen.register_feature_pass)
	local fps = K.feature_passes
	if fps[1] then
		local ctx = K.fctx
		ctx.data, ctx.minp, ctx.maxp, ctx.emin, ctx.emax = data, minp, maxp, emin, emax
		ctx.ystride, ctx.zstride, ctx.sx, ctx.sz, ctx.bx = ystride, zstride, sx, sz, bx
		ctx.top_max, ctx.water_max = top_max, water_max
		for i = 1, #fps do fps[i].fn(ctx) end
	end
	if K.FEAT.FALLS and minp.y <= water_max then
		K.FEAT.find_falls(minp, maxp, bx)
	end

	if PROFILE then lap(5) end
	if K.GEOL and minp.y <= top_max then
		K.GEOL.veins(data, emin, ystride, zstride, minp, maxp, top_max)
	end
	-- feature mods' surface passes (geoform.mapgen.register_surface_pass)
	if K.surface_passes[1] and minp.y <= top_max + 1 then
		local ctx = K.sctx
		ctx.data, ctx.minp, ctx.maxp, ctx.emin, ctx.emax = data, minp, maxp, emin, emax
		ctx.ystride, ctx.zstride, ctx.sx, ctx.sz = ystride, zstride, sx, sz
		ctx.top, ctx.water, ctx.tinted = K.TOP, K.WL, K.TID
		ctx.heat = K.tinting and K.HEATC or nil
		for i = 1, #K.surface_passes do K.surface_passes[i](ctx) end
	end
	-- Grass takes the colour of the climate it grows in.
	if K.tinting and minp.y <= top_max + 1 then
		local TINT, TID = K.TINT, K.TID
		ci = 0
		for z = minp.z, maxp.z do
			for x = minp.x, maxp.x do
				ci = ci + 1
				local top = TOP[ci]
				if top >= minp.y - 1 and top < emax.y then
					local v = (z - ez) * zstride + (x - ex) + 1 + (top - ey) * ystride
					if TID[data[v]] then
						np2 = np2 + 2
						p2q[np2 - 1], p2q[np2] = v, TINT[ci]
					end
					if TID[data[v + ystride]] then
						np2 = np2 + 2
						p2q[np2 - 1], p2q[np2] = v + ystride, TINT[ci]
					end
				end
			end
		end
	end
	vm:set_data(data)
	-- param2 is only read/written when this chunk actually needs it.
	if np2 > 0 then
		local p2data = vm:get_param2_data(p2buf)
		for i = 1, np2, 2 do p2data[p2q[i]] = p2q[i + 1] end
		vm:set_param2_data(p2data)
	end

	if PROFILE then lap(6) end
	-- 6. Ores (engine, C++), then queued schematics, then light.
	if minp.y <= top_max then
		core.generate_ores(vm, minp, maxp)
		strip_blob_dirt(vm, minp, maxp)
		if K.ores_spill then K.keep_shell(vm, data, minp, maxp, emin, emax) end
	end
	if PROFILE then lap(7) end
	for i = 1, nq do
		local q = schem_q[i]
		local c = q.c
		core.place_schematic_on_vmanip(vm, q.pos, q.schem, q.rot, nil, c.force, c.flags)
	end
	if GIANTS[1] then
		core.save_gen_notify("geoform:giants", GIANTS)
		GIANTS = {}
	end

	if PROFILE then lap(8) end
	-- Let water flow where it has room, like the engine mapgens: a creek
	-- dropping down a steep bank becomes a small cascade instead of a
	-- staircase of still water blocks.
	vm:update_liquids()
	-- Light the chunk (plus one node above/below), like the engine mapgens.
	vm:calc_lighting({x = minp.x, y = minp.y - 1, z = minp.z},
		{x = maxp.x, y = maxp.y + 1, z = maxp.z})
	if PROFILE then lap(9) end
end

core.register_on_generated(function(vm, minp, maxp)
	if not BEDROCK.built then build_bedrock() end
	if not PROFILE then
		generate(vm, minp, maxp)
		return
	end
	local t0 = clock()
	tprev = t0
	local sky = generate(vm, minp, maxp)
	prof_t = prof_t + (clock() - t0)
	prof_n = prof_n + 1
	if sky then prof_sky = prof_sky + 1 end
	if prof_n % 100 == 0 then
		core.log("action", ("[geoform] %d chunks (%d sky), avg %.2f ms/chunk on this thread")
			:format(prof_n, prof_sky, prof_t / prof_n / 1000))
		local parts = {}
		local real = max(prof_n - prof_sky, 1)
		for k = 1, #ST do
			parts[#parts + 1] = ("%s %.1f"):format(ST_NAMES[k], ST[k] / real / 1000)
		end
		core.log("action", "[geoform]   ms per ground chunk: " .. table.concat(parts, ", "))
	end
end)
