-- Geoform's own biome set for Minetest Game (setting geoform_biome_palette).
--
-- One or two land biomes for each real-world climate zone (Whittaker),
-- each with its shore and sea floor, built from Minetest Game's nodes,
-- trees and plants. Climate points are the centres of the zones on a test
-- planet (see README, "Biome palette"). It replaces the game's biomes and
-- the decorations tied to them; decorations of other mods stay.

local P = {}

-- Minetest Game's biomes (default mod). The palette is only used when no
-- other mod has added biomes of its own.
local MTG = {}
for _, n in ipairs({"icesheet", "tundra_highland", "tundra", "taiga", "snowy_grassland",
		"grassland", "coniferous_forest", "deciduous_forest", "desert", "sandstone_desert",
		"cold_desert", "savanna", "rainforest"}) do
	MTG[n] = true
	for _, s in ipairs({"_ocean", "_under", "_beach", "_dunes", "_shore", "_swamp"}) do
		MTG[n .. s] = true
	end
end

function P.applies()
	local game = core.get_game_info and core.get_game_info()
	if not (game and game.id == "minetest" and core.get_modpath("default")) then
		return false, "not Minetest Game"
	end
	for name in pairs(core.registered_biomes) do
		if not MTG[name] then
			return false, "biome '" .. name .. "' comes from another mod"
		end
	end
	return true
end

local function noise(offset, scale, spread, seed, octaves, persist, flags)
	return {offset = offset, scale = scale, spread = {x = spread, y = spread, z = spread},
		seed = seed, octaves = octaves or 3, persist = persist or 0.6, flags = flags}
end

local function exists(n)
	return core.registered_nodes[n] ~= nil
end

function P.register(sea)
	local dpath = core.get_modpath("default") .. "/schematics/"
	local LAND = sea + 3        -- land from here up
	local SHORE = sea - 2       -- shore band: shallows and beach, up to LAND - 1
	local OCEAN = sea - 3       -- sea floor up to here
	local CENTER = "place_center_x, place_center_z"

	-- Land biomes: climate point, cover, shore and sea type.
	-- shore: gravel, dunes, sand, desert, dry (dry dirt and papyrus),
	-- swamp (dirt, papyrus and jungle trees) or none.
	-- sea: ice, gravel, kelp, sand or coral.
	local LANDS = {
		{"ice_sheet", -8, 30, top = "default:snowblock", fill = "default:ice", df = 4,
			dust = "default:snowblock", bed = "default:gravel", shore = "none", sea = "ice"},
		{"tundra", 29, 48, top = "default:permafrost_with_stones", fill = "default:permafrost",
			df = 1, bed = "default:gravel", shore = "gravel", sea = "gravel"},
		{"polar_desert", 28, 2, top = "default:gravel", fill = "default:permafrost", df = 2,
			bed = "default:gravel", shore = "gravel", sea = "gravel"},
		{"snowy_taiga", 43, 45, top = "default:dirt_with_snow", fill = "default:dirt", df = 3,
			dust = "default:snow", bed = "default:gravel", shore = "gravel", sea = "kelp"},
		{"boreal_forest", 43, 73, top = "default:dirt_with_coniferous_litter",
			fill = "default:dirt", df = 3, bed = "default:gravel", shore = "gravel", sea = "kelp"},
		{"temperate_desert", 70, 12, top = "default:silver_sand", fill = "default:silver_sand",
			df = 2, shore = "sand", sea = "kelp"},
		{"dry_steppe", 62, 35, top = "default:dry_dirt_with_dry_grass", fill = "default:dry_dirt",
			df = 3, shore = "dunes", sea = "kelp"},
		{"prairie", 73, 42, top = "default:dirt_with_grass", fill = "default:dirt", df = 3,
			shore = "dunes", sea = "kelp"},
		{"shrubland", 69, 55, top = "default:dirt_with_dry_grass", fill = "default:dirt", df = 3,
			shore = "dunes", sea = "kelp"},
		{"deciduous_forest", 70, 71, top = "default:dirt_with_grass", fill = "default:dirt",
			df = 3, shore = "dunes", sea = "kelp"},
		{"mixed_forest", 56, 56, top = "default:dirt_with_grass", fill = "default:dirt", df = 3,
			shore = "dunes", sea = "kelp"},
		{"coniferous_forest", 58, 82, top = "default:dirt_with_coniferous_litter",
			fill = "default:dirt", df = 3, shore = "dunes", sea = "kelp"},
		{"desert", 88, 10, top = "default:desert_sand", fill = "default:desert_sand", df = 1,
			stone = "default:desert_stone", shore = "desert", sea = "coral"},
		{"sand_desert", 87, 25, top = "default:sand", fill = "default:sand", df = 1,
			stone = "default:sandstone", shore = "sand", sea = "coral"},
		{"savanna", 84, 48, top = "default:dry_dirt_with_dry_grass", fill = "default:dry_dirt",
			df = 3, shore = "dry", sea = "coral"},
		{"tropical_dry_forest", 87, 74, top = "default:dirt_with_grass", fill = "default:dirt",
			df = 3, shore = "swamp", sea = "coral"},
		{"rainforest", 90, 92, top = "default:dirt_with_rainforest_litter",
			fill = "default:dirt", df = 3, shore = "swamp", sea = "coral"},
	}

	local SHORES = {
		gravel = {top = "default:gravel", fill = "default:gravel", df = 2},
		dunes = {top = "default:sand", fill = "default:sand", df = 3},
		sand = {top = "default:sand", fill = "default:sand", df = 3},
		desert = {top = "default:desert_sand", fill = "default:desert_sand", df = 3,
			stone = "default:desert_stone"},
		dry = {top = "default:dry_dirt", fill = "default:dry_dirt", df = 2},
		swamp = {top = "default:dirt", fill = "default:dirt", df = 3},
	}
	local SEAS = {
		ice = {top = "default:gravel", fill = "default:gravel", df = 2,
			wtop = "default:ice", dwtop = 10},
		gravel = {top = "default:gravel", fill = "default:gravel", df = 2},
		kelp = {top = "default:sand", fill = "default:sand", df = 3},
		sand = {top = "default:sand", fill = "default:sand", df = 3},
		coral = {top = "default:sand", fill = "default:sand", df = 3},
	}

	local by_shore, by_sea = {}, {}
	local function name(n) return "geoform:" .. n end
	for _, b in ipairs(LANDS) do
		local n, heat, hum = b[1], b[2], b[3]
		core.register_biome({
			name = name(n), heat_point = heat, humidity_point = hum,
			y_min = LAND, y_max = 31000,
			node_dust = b.dust, node_top = b.top, depth_top = 1,
			node_filler = b.fill, depth_filler = b.df, node_stone = b.stone,
			node_riverbed = b.bed or "default:sand", depth_riverbed = 2,
			node_water_top = b.sea == "ice" and "default:ice" or nil,
			depth_water_top = b.sea == "ice" and 10 or nil,
			node_dungeon = b.stone == "default:desert_stone" and "default:desert_stone" or nil,
		})
		local s = SHORES[b.shore]
		if s then
			core.register_biome({
				name = name(n .. "_shore"), heat_point = heat, humidity_point = hum,
				y_min = SHORE, y_max = LAND - 1,
				node_dust = b.dust, node_top = s.top, depth_top = 1,
				node_filler = s.fill, depth_filler = s.df, node_stone = s.stone or b.stone,
				node_riverbed = b.bed or "default:sand", depth_riverbed = 2,
			})
			by_shore[b.shore] = by_shore[b.shore] or {}
			table.insert(by_shore[b.shore], name(n .. "_shore"))
		end
		local o = SEAS[b.sea]
		core.register_biome({
			name = name(n .. "_ocean"), heat_point = heat, humidity_point = hum,
			y_min = -255, y_max = OCEAN,
			node_top = o.top, depth_top = 1, node_filler = o.fill, depth_filler = o.df,
			node_stone = b.stone, node_riverbed = b.bed or "default:sand", depth_riverbed = 2,
			node_water_top = o.wtop, depth_water_top = o.dwtop,
		})
		by_sea[b.sea] = by_sea[b.sea] or {}
		table.insert(by_sea[b.sea], name(n .. "_ocean"))
	end

	-- Decorations ---------------------------------------------------------

	local function biomes(list)
		local out = {}
		for _, n in ipairs(list) do out[#out + 1] = name(n) end
		return out
	end
	local function simple(def)
		def.deco_type = "simple"
		def.sidelen = def.sidelen or 16
		def.y_min = def.y_min or LAND
		def.y_max = def.y_max or 31000
		core.register_decoration(def)
	end
	local function tree(file, on, bl, np, extra)
		local def = {
			deco_type = "schematic", place_on = on, sidelen = 16, biomes = biomes(bl),
			y_min = LAND, y_max = 31000, schematic = dpath .. file .. ".mts",
			flags = CENTER, rotation = "random",
		}
		if type(np) == "number" then def.fill_ratio = np else def.noise_params = np end
		for k, v in pairs(extra or {}) do def[k] = v end
		core.register_decoration(def)
	end
	local function log(file, on, bl, fill)
		tree(file, on, bl, fill, {place_offset_y = 1, flags = "place_center_x",
			spawn_by = on, num_spawn_by = 8})
	end

	local GRASS = "default:dirt_with_grass"
	local DRY = "default:dry_dirt_with_dry_grass"
	local DGRASS = "default:dirt_with_dry_grass"
	local LITTER = "default:dirt_with_coniferous_litter"
	local SNOWY = "default:dirt_with_snow"
	local JLITTER = "default:dirt_with_rainforest_litter"

	-- Ground patches first (they change the node other decorations stand on).
	simple({place_on = {"default:permafrost_with_stones"}, sidelen = 4,
		noise_params = noise(-0.8, 2.0, 100, 53995), biomes = biomes({"tundra"}),
		decoration = "default:permafrost_with_moss", place_offset_y = -1,
		flags = "force_placement"})
	simple({place_on = {"default:gravel"}, sidelen = 4,
		noise_params = noise(-0.6, 1.5, 60, 1414), biomes = biomes({"polar_desert"}),
		decoration = "default:permafrost_with_stones", place_offset_y = -1,
		flags = "force_placement"})
	simple({place_on = {DRY}, sidelen = 4, noise_params = noise(-1.5, -1.5, 200, 329),
		biomes = biomes({"savanna", "dry_steppe"}), decoration = "default:dry_dirt",
		place_offset_y = -1, flags = "force_placement"})
	-- grassy glades in the rainforest and coniferous forest floor
	simple({place_on = {JLITTER}, sidelen = 4, noise_params = noise(-0.1, 0.9, 24, 6122),
		biomes = biomes({"rainforest"}), decoration = GRASS, place_offset_y = -1,
		flags = "force_placement"})
	simple({place_on = {LITTER}, sidelen = 4, noise_params = noise(-0.25, 0.9, 24, 6123),
		biomes = biomes({"coniferous_forest"}), decoration = GRASS, place_offset_y = -1,
		flags = "force_placement"})
	simple({place_on = {"default:permafrost_with_stones", "default:permafrost_with_moss",
			"default:gravel"}, sidelen = 4, noise_params = noise(0, 1.0, 100, 172555),
		biomes = biomes({"tundra", "polar_desert", "tundra_shore", "polar_desert_shore"}),
		y_min = SHORE, decoration = "default:snow"})

	-- Trees
	-- Geoform's own trees (schematics/<species>_<form>_<n>.mts, made by
	-- trees.lua): each form's density is shared by its variants, and the
	-- tallest go first so they get the room. The files have two rows below
	-- the ground.
	local spath = core.get_modpath("geoform") .. "/schematics/"
	local GS = {}
	for _, f in ipairs(core.get_dir_list(spath, false) or {}) do
		local species, form, n = f:match("^(%a+)_(%a+)_(%d+)%.mts$")
		if species then
			local key = species .. "_" .. form
			GS[key] = GS[key] or {}
			table.insert(GS[key], {n = tonumber(n), file = spath .. f})
		end
	end
	for _, list in pairs(GS) do
		table.sort(list, function(a, b) return a.n < b.n end)
	end
	local function grove(kind, on, bl, np, extra)
		local list = GS[kind] or {}
		for i, e in ipairs(list) do
			local def = {
				deco_type = "schematic", place_on = on, sidelen = 16, biomes = biomes(bl),
				y_min = LAND, y_max = 31000, schematic = e.file,
				flags = CENTER, rotation = "random", place_offset_y = -2,
			}
			if type(np) == "number" then
				def.fill_ratio = np / #list
			else
				local q = table.copy(np)
				q.offset, q.scale, q.seed = q.offset / #list, q.scale / #list, q.seed + i
				def.noise_params = q
			end
			for k, v in pairs(extra or {}) do def[k] = v end
			core.register_decoration(def)
		end
	end
	local function jungle(form, ...) grove("jungle_" .. form, ...) end

	-- conifers: old-growth giants first, in the wettest and coolest forests
	grove("pine_old", {LITTER}, {"coniferous_forest"}, noise(0.0006, 0.0015, 250, 16, 3, 0.66))
	grove("pine_old", {LITTER}, {"boreal_forest"}, noise(0.0002, 0.0008, 250, 17, 3, 0.66))
	grove("pine_oldsnowy", {SNOWY}, {"snowy_taiga"}, noise(0.0002, 0.0008, 250, 18, 3, 0.66))
	-- treeline krummholz (the mapgen keeps it to the cold edge of the
	-- forest, where it thins out the full-sized trees; decoration name
	-- geoform:krummholz). Wind-sheared towards the east.
	local KRUMM = {name = "geoform:krummholz", rotation = "0"}
	grove("pine_krumm", {LITTER, "default:permafrost_with_moss"}, {"boreal_forest", "tundra"},
		0.03, KRUMM)
	grove("pine_krummsnowy", {SNOWY, "default:permafrost_with_stones"}, {"snowy_taiga", "tundra"},
		0.03, KRUMM)
	grove("pine_snowy", {SNOWY}, {"snowy_taiga"}, noise(0.008, 0.03, 250, 2, 3, 0.66))
	grove("pine_spruce", {LITTER}, {"boreal_forest", "coniferous_forest"},
		noise(0.010, 0.048, 250, 2, 3, 0.66))
	grove("pine_spruce", {GRASS, LITTER}, {"mixed_forest"}, noise(0.005, 0.008, 250, 5, 3, 0.66))
	grove("pine_scots", {LITTER}, {"boreal_forest"}, noise(0.002, 0.004, 250, 6, 3, 0.66))
	grove("pine_scots", {GRASS, LITTER}, {"mixed_forest"}, noise(0.003, 0.004, 250, 7, 3, 0.66))
	grove("pine_small", {SNOWY}, {"snowy_taiga"}, noise(0.008, -0.03, 250, 2, 3, 0.66))
	grove("pine_small", {LITTER}, {"boreal_forest", "coniferous_forest"},
		noise(0.010, -0.048, 250, 2, 3, 0.66))
	tree("pine_bush", {SNOWY}, {"snowy_taiga"}, noise(-0.004, 0.01, 100, 137, 3, 0.7))
	log("pine_log", LITTER, {"boreal_forest", "coniferous_forest"}, 0.0018)
	log("pine_log", SNOWY, {"snowy_taiga"}, 0.0012)
	-- apple: forest and orchard-like trees, old ones alone on the prairie
	grove("apple_old", {GRASS}, {"prairie"}, noise(0, 0.0008, 250, 14, 3, 0.66))
	grove("apple_old", {GRASS}, {"deciduous_forest"}, 0.0003)
	grove("apple_tall", {GRASS}, {"deciduous_forest"}, noise(0.014, 0.009, 250, 2, 3, 0.66))
	grove("apple_broad", {GRASS}, {"deciduous_forest"}, noise(0.008, 0.005, 250, 15, 3, 0.66))
	grove("apple_broad", {GRASS}, {"mixed_forest", "tropical_dry_forest"},
		noise(0.001, 0.002, 250, 2, 3, 0.66))
	grove("apple_young", {GRASS}, {"deciduous_forest", "prairie"}, 0.001)
	log("apple_log", GRASS, {"deciduous_forest"}, 0.0015)
	-- aspen and birch
	grove("aspen_tall", {GRASS}, {"deciduous_forest"}, noise(0.0, -0.015, 250, 2, 3, 0.66))
	grove("aspen_tall", {GRASS, LITTER}, {"mixed_forest"}, noise(0.009, 0.007, 250, 3, 3, 0.66))
	grove("aspen_tall", {LITTER}, {"coniferous_forest"}, noise(0.0, 0.004, 250, 4, 3, 0.66))
	grove("birch_clump", {GRASS, LITTER}, {"mixed_forest", "boreal_forest"},
		noise(0.003, 0.004, 250, 11, 3, 0.66))
	grove("birch_single", {GRASS, LITTER}, {"mixed_forest", "boreal_forest", "deciduous_forest"},
		noise(0.002, 0.004, 250, 12, 3, 0.66))
	grove("aspen_young", {GRASS, LITTER}, {"mixed_forest", "deciduous_forest"}, 0.002)
	log("aspen_log", GRASS, {"mixed_forest", "deciduous_forest"}, 0.0012)
	-- acacia
	grove("acacia_umbrella", {DRY}, {"savanna"}, noise(0.0008, 0.0024, 250, 2, 3, 0.66))
	grove("acacia_wide", {DRY}, {"savanna"}, noise(0.0003, 0.001, 250, 13, 3, 0.66))
	grove("acacia_umbrella", {GRASS}, {"tropical_dry_forest"}, noise(0.004, 0.004, 250, 7, 3, 0.66))
	log("acacia_log", DRY, {"savanna"}, 0.0008)
	-- jungle
	jungle("emergent", {JLITTER}, {"rainforest"}, noise(0.002, 0.004, 250, 2685, 3, 0.7))
	jungle("canopy", {JLITTER}, {"rainforest"}, 0.045)
	jungle("canopy", {GRASS}, {"tropical_dry_forest"}, noise(0.01, 0.02, 250, 8, 3, 0.66))
	jungle("understory", {JLITTER}, {"rainforest"}, 0.03)
	jungle("understory", {GRASS}, {"tropical_dry_forest"}, noise(0.002, 0.006, 250, 9, 3, 0.66))
	log("jungle_log", JLITTER, {"rainforest"}, 0.005)
	-- swamp shores: stilt-rooted trees standing in the shallows
	jungle("stilt", {"default:dirt"}, {"tropical_dry_forest_shore", "rainforest_shore"},
		noise(0.0, -0.06, 200, 354, 1, 0.5), {y_min = SHORE, y_max = LAND - 1})

	-- Bushes and cacti
	tree("bush", {GRASS}, {"prairie", "deciduous_forest", "tropical_dry_forest"},
		noise(-0.004, 0.01, 100, 137, 3, 0.7))
	tree("bush", {DGRASS}, {"shrubland"}, noise(0.02, 0.02, 100, 137, 3, 0.7))
	tree("blueberry_bush", {GRASS, LITTER, SNOWY, DGRASS},
		{"prairie", "mixed_forest", "boreal_forest", "coniferous_forest", "shrubland", "tundra"},
		noise(-0.004, 0.01, 100, 697, 3, 0.7), {place_offset_y = 1})
	tree("acacia_bush", {DRY, DGRASS}, {"savanna", "shrubland"},
		noise(-0.004, 0.01, 100, 90155, 3, 0.7))
	tree("large_cactus", {"default:desert_sand"}, {"desert"},
		noise(-0.0003, 0.0009, 200, 230, 3, 0.6))
	simple({place_on = {"default:desert_sand"}, noise_params = noise(-0.0003, 0.0009, 200, 230),
		biomes = biomes({"desert"}), decoration = "default:cactus", height = 2, height_max = 5})
	simple({place_on = {"default:desert_sand", "default:sand", "default:silver_sand",
			"default:gravel", "default:permafrost_with_stones", DRY},
		noise_params = noise(0, 0.02, 200, 329),
		biomes = biomes({"desert", "sand_desert", "temperate_desert", "polar_desert", "tundra",
			"dry_steppe"}),
		decoration = "default:dry_shrub", param2 = 4})

	-- Grass, ferns and plants
	for len = 1, 5 do
		simple({place_on = {GRASS}, noise_params = noise(0.2 - 0.03 * len, 0.1, 200, 329),
			biomes = biomes({"prairie"}), decoration = "default:grass_" .. len})
		simple({place_on = {GRASS}, noise_params = noise(0.03 - 0.01 * len, 0.03, 200, 329),
			biomes = biomes({"deciduous_forest", "mixed_forest", "tropical_dry_forest"}),
			decoration = "default:grass_" .. len})
		simple({place_on = {DRY, DGRASS}, noise_params = noise(0.10 - 0.015 * len, 0.06, 200, 329),
			biomes = biomes({"savanna", "dry_steppe", "shrubland"}),
			decoration = "default:dry_grass_" .. len})
	end
	simple({place_on = {"default:silver_sand"}, noise_params = noise(-0.01, 0.02, 200, 330),
		biomes = biomes({"temperate_desert"}), decoration = "default:dry_grass_1"})
	for len = 1, 3 do
		-- (the grassy glades in the coniferous forest stay bare)
		simple({place_on = {LITTER}, noise_params = noise(0, 0.2, 100, 14936 + len, 3, 0.7),
			biomes = biomes({"coniferous_forest", "boreal_forest", "mixed_forest"}),
			decoration = "default:fern_" .. len})
		simple({place_on = {GRASS}, noise_params = noise(0, 0.2, 100, 14936 + len, 3, 0.7),
			biomes = biomes({"mixed_forest"}), decoration = "default:fern_" .. len})
		simple({place_on = {"default:sand"}, noise_params = noise(-0.7, 4.0, 16, 513337, 1, 0.0,
				"absvalue, eased"),
			biomes = biomes({"prairie_shore", "dry_steppe_shore", "shrubland_shore",
				"deciduous_forest_shore", "mixed_forest_shore", "coniferous_forest_shore"}),
			y_min = SHORE, y_max = LAND - 1, decoration = "default:marram_grass_" .. len})
	end
	simple({place_on = {JLITTER}, fill_ratio = 0.1, biomes = biomes({"rainforest"}),
		decoration = "default:junglegrass"})
	simple({place_on = {GRASS}, fill_ratio = 0.02, biomes = biomes({"tropical_dry_forest"}),
		decoration = "default:junglegrass"})
	core.register_decoration({deco_type = "schematic", place_on = {"default:dirt"}, sidelen = 16,
		noise_params = noise(-0.3, 0.7, 200, 354, 3, 0.7),
		biomes = biomes({"tropical_dry_forest_shore", "rainforest_shore"}),
		y_min = SHORE, y_max = LAND - 1, schematic = dpath .. "papyrus_on_dirt.mts"})
	core.register_decoration({deco_type = "schematic", place_on = {"default:dry_dirt"},
		sidelen = 16, noise_params = noise(-0.3, 0.7, 200, 354, 3, 0.7),
		biomes = biomes({"savanna_shore"}), y_min = SHORE, y_max = LAND - 1,
		schematic = dpath .. "papyrus_on_dry_dirt.mts"})

	-- Sea floor
	core.register_decoration({deco_type = "simple", place_on = {"default:sand"},
		place_offset_y = -1, sidelen = 4, noise_params = noise(-4, 4, 50, 7013, 3, 0.7),
		biomes = biomes({"desert_ocean", "sand_desert_ocean", "savanna_ocean",
			"tropical_dry_forest_ocean", "rainforest_ocean"}),
		y_min = sea - 9, y_max = sea - 3, flags = "force_placement",
		decoration = {"default:coral_green", "default:coral_pink", "default:coral_cyan",
			"default:coral_brown", "default:coral_orange", "default:coral_skeleton"}})
	local kelp = {}
	for _, n in ipairs(by_sea.kelp or {}) do kelp[#kelp + 1] = n end
	core.register_decoration({deco_type = "simple", place_on = {"default:sand"},
		place_offset_y = -1, sidelen = 16, noise_params = noise(-0.04, 0.1, 200, 87112, 3, 0.7),
		biomes = kelp, y_min = sea - 11, y_max = sea - 6, flags = "force_placement",
		decoration = "default:sand_with_kelp", param2 = 48, param2_max = 96})

	-- Flowers, mushrooms, lilies (flowers mod)
	if core.get_modpath("flowers") then
		local flowers = {
			{"rose", {"prairie", "deciduous_forest", "shrubland"}},
			{"tulip", {"prairie", "deciduous_forest", "mixed_forest"}},
			{"dandelion_yellow", {"prairie", "deciduous_forest", "mixed_forest"}},
			{"dandelion_white", {"prairie", "mixed_forest", "boreal_forest"}},
			{"chrysanthemum_green", {"prairie", "deciduous_forest"}},
			{"geranium", {"prairie", "shrubland", "tropical_dry_forest"}},
			{"viola", {"prairie", "deciduous_forest", "mixed_forest", "shrubland"}},
			{"tulip_black", {"deciduous_forest", "tropical_dry_forest"}},
		}
		for i, f in ipairs(flowers) do
			if exists("flowers:" .. f[1]) then
				simple({place_on = {GRASS, DGRASS, LITTER}, noise_params = noise(-0.02, 0.04, 200,
						436 + i * 97), biomes = biomes(f[2]), decoration = "flowers:" .. f[1]})
			end
		end
		for i, m in ipairs({"mushroom_brown", "mushroom_red"}) do
			if exists("flowers:" .. m) then
				simple({place_on = {LITTER, JLITTER}, noise_params = noise(0, 0.006, 250,
						2 + i), biomes = biomes({"mixed_forest", "coniferous_forest",
						"boreal_forest", "rainforest"}),
					decoration = "flowers:" .. m})
				simple({place_on = {GRASS}, noise_params = noise(0, 0.006, 250, 2 + i),
					biomes = biomes({"deciduous_forest", "mixed_forest"}),
					decoration = "flowers:" .. m})
			end
		end
		if exists("flowers:waterlily_waving") then
			simple({place_on = {"default:dirt", "default:dry_dirt"},
				noise_params = noise(-0.12, 0.3, 200, 33, 3, 0.7),
				biomes = biomes({"tropical_dry_forest_shore", "rainforest_shore", "savanna_shore",
					"deciduous_forest_shore"}),
				y_min = sea - 1, y_max = sea - 1, decoration = "flowers:waterlily_waving",
				param2 = 0, param2_max = 3, place_offset_y = 1})
		end
	end
	if core.get_modpath("farming") and exists("farming:cotton_wild") then
		simple({place_on = {DRY}, noise_params = noise(-0.1, 0.1, 50, 4242, 3, 0.7),
			biomes = biomes({"savanna"}), decoration = "farming:cotton_wild"})
	end
	if core.get_modpath("butterflies") and exists("butterflies:butterfly_white") then
		simple({place_on = {GRASS}, place_offset_y = 2, sidelen = 80, fill_ratio = 0.005,
			biomes = biomes({"prairie", "deciduous_forest", "shrubland"}),
			decoration = {"butterflies:butterfly_white", "butterflies:butterfly_red",
				"butterflies:butterfly_violet"},
			spawn_by = "group:flower", num_spawn_by = 1})
	end
	if core.get_modpath("fireflies") and exists("fireflies:hidden_firefly") then
		simple({place_on = {GRASS, LITTER, JLITTER, "default:dirt"}, fill_ratio = 0.0005,
			biomes = biomes({"deciduous_forest", "mixed_forest", "coniferous_forest",
				"tropical_dry_forest", "rainforest", "rainforest_shore"}),
			y_min = SHORE, decoration = "fireflies:hidden_firefly"})
	end
end

-- Grass coloured by climate (and dry dirt recoloured, below): dirt with grass, both dry grass dirts and
-- the grass and dry grass plants share greyscale textures and one palette
-- (textures/geoform_grass_palette.png, moisture and heat steps). The
-- mapgen sets each grass node's param2 from the heat and humidity where
-- it stands, so green grass fades through gold into straw with the
-- climate and the grass biomes blend into each other. Grass made later
-- (spreading, placed by a player) takes the colour of the grass next to
-- it.
local PALETTE = "geoform_grass_palette.png"
local DIRTS = {
	["default:dirt_with_grass"] = {"default_dirt.png", "#5a8c38"},
	["default:dirt_with_grass_footsteps"] = {"default_dirt.png", "#5a8c38", "^default_footprint.png"},
	["default:dirt_with_dry_grass"] = {"default_dirt.png", "#b09460"},
	["default:dry_dirt_with_dry_grass"] = {"default_dry_dirt.png", "#b09460"},
}
local PLANTS = {}
for i = 1, 5 do
	PLANTS["default:grass_" .. i] = "geoform_grass_tint_" .. i .. ".png"
	PLANTS["default:dry_grass_" .. i] = "geoform_dry_grass_tint_" .. i .. ".png"
end
local TINTED = {}
for n in pairs(DIRTS) do TINTED[n] = true end
for n in pairs(PLANTS) do TINTED[n] = true end

local function neighbour_colour(pos)
	local p = {x = 0, y = 0, z = 0}
	for _, dy in ipairs({0, -1, 1}) do
		for dz = -1, 1 do
			for dx = -1, 1 do
				if dx ~= 0 or dz ~= 0 or dy ~= 0 then
					p.x, p.y, p.z = pos.x + dx, pos.y + dy, pos.z + dz
					local n = core.get_node(p)
					if TINTED[n.name] and n.param2 ~= 0 then return n.param2 end
				end
			end
		end
	end
	return 0
end

local function take_colour(pos)
	local node = core.get_node(pos)
	if node.param2 ~= 0 then return end
	local c = neighbour_colour(pos)
	if c ~= 0 then
		node.param2 = c
		core.swap_node(pos, node)
	end
end

local function chain(old)
	if not old then return take_colour end
	return function(pos, ...)
		take_colour(pos)
		return old(pos, ...)
	end
end

local function retint(tex)
	return (tex:gsub("default_(d?r?y?_?grass_%d)", "geoform_%1"))
end

function P.tint()
	for name, d in pairs(DIRTS) do
		local def = core.registered_nodes[name]
		if def then
			local dirt = {name = d[1], color = "white"}
			core.override_item(name, {
				paramtype2 = "color",
				palette = PALETTE,
				color = d[2],
				tiles = {"geoform_grass_tint.png" .. (d[3] or ""), dirt, dirt},
				overlay_tiles = {"", "", {name = "geoform_grass_tint_side.png", tileable_vertical = false}},
				on_construct = chain(def.on_construct),
			})
		end
	end
	for name, tex in pairs(PLANTS) do
		local def = core.registered_nodes[name]
		if def then
			-- inventory and wield images keep fixed colours
			core.override_item(name, {
				paramtype2 = "color",
				palette = PALETTE,
				tiles = {tex},
				inventory_image = retint(def.inventory_image or ""),
				wield_image = retint(def.wield_image or ""),
				on_construct = chain(def.on_construct),
			})
		end
	end
	local names = {}
	for n in pairs(TINTED) do names[#names + 1] = n end
	core.ipc_set("geoform:grass_tint", names)

	-- Dry dirt: a muted loam brown (geoform_dry_dirt.png) in place of
	-- the orange tan, on every node that uses it (dry dirt, the dry grass
	-- dirt, Minetest Game's dry soil).
	local function redirt(t)
		if type(t) == "string" then
			return (t:gsub("default_dry_dirt%.png", "geoform_dry_dirt.png"))
		elseif type(t) == "table" and type(t.name) == "string" then
			t = table.copy(t)
			t.name = t.name:gsub("default_dry_dirt%.png", "geoform_dry_dirt.png")
		end
		return t
	end
	local function uses(list)
		for _, t in ipairs(list or {}) do
			local n = type(t) == "table" and t.name or t
			if type(n) == "string" and n:find("default_dry_dirt.png", 1, true) then return true end
		end
	end
	for name, def in pairs(core.registered_nodes) do
		if uses(def.tiles) or uses(def.overlay_tiles) then
			local o = {}
			for _, k in ipairs({"tiles", "overlay_tiles"}) do
				if def[k] then
					o[k] = {}
					for i, t in ipairs(def[k]) do o[k][i] = redirt(t) end
				end
			end
			core.override_item(name, o)
		end
	end
end

-- Autumn: leaf colours for the broadleaf trees, used by the mapgen for
-- trees in cool country (the colder, the more of them turn), one colour
-- per tree. Aspen and birch turn gold, the apple trees orange and red.
local AUTUMN = {
	["default:leaves"] = {{"orange", -76, 70, 12}, {"red", -98, 80, 8}, {"amber", -64, 60, 14}},
	["default:aspen_leaves"] = {{"gold", -40, 25, 8}, {"amber", -54, 30, 4}},
}
local AUTUMN_TRUNKS = {["default:leaves"] = "default:tree",
	["default:aspen_leaves"] = "default:aspen_tree"}

function P.autumn()
	local out = {}
	for base, colours in pairs(AUTUMN) do
		local def = core.registered_nodes[base]
		if def then
			local list, short = {}, base:match(":(.+)$")
			for _, c in ipairs(colours) do
				local name = "geoform:" .. short .. "_" .. c[1]
				local mod = ("^[hsl:%d:%d:%d"):format(c[2], c[3], c[4])
				local nd = table.copy(def)
				nd.description = def.description
				nd.tiles, nd.special_tiles = {}, nil
				for i, t in ipairs(def.tiles) do
					nd.tiles[i] = type(t) == "string" and t .. mod or t
				end
				if def.special_tiles then
					nd.special_tiles = {}
					for i, t in ipairs(def.special_tiles) do
						nd.special_tiles[i] = type(t) == "string" and t .. mod or t
					end
				end
				nd.groups = table.copy(def.groups or {})
				nd.groups.not_in_creative_inventory = 1
				nd.drop = def.drop or base
				nd.name, nd.mod_origin, nd.type = nil, nil, nil
				core.register_node(":" .. name, nd)
				list[#list + 1] = name
			end
			if default and default.register_leafdecay then
				default.register_leafdecay({trunks = {AUTUMN_TRUNKS[base]}, leaves = list, radius = 3})
			end
			out[base] = list
		end
	end
	return out
end

-- Replace Minetest Game's biomes and the decorations tied to them.
function P.apply(sea)
	P.tint()
	geoform.autumn = P.autumn()
	-- trees thin out towards the treeline (heat, after the drop with
	-- altitude): full-sized trees fade out from heat 40 to 30, krummholz
	-- grows from 24 to 40, thickest around 32
	core.ipc_set("geoform:treeline", {lo = 30, hi = 40, tall = 9, klo = 24, khi = 40})
	local keep = {}
	for key, def in pairs(core.registered_decorations) do
		local bl = def.biomes
		if type(bl) ~= "table" then bl = {bl} end
		local tied = false
		for _, b in ipairs(bl) do
			if type(b) == "string" and MTG[b] then tied = true end
		end
		if not tied then keep[#keep + 1] = {key = key, def = def} end
	end
	table.sort(keep, function(a, b)
		local na, nb = type(a.key) == "number", type(b.key) == "number"
		if na ~= nb then return na end
		if na then return a.key < b.key end
		return tostring(a.key) < tostring(b.key)
	end)
	-- Ores: names of the removed biomes are left out of their biome lists
	-- (a Lua mapgen places biome ores everywhere anyway); rock strata of
	-- those biomes alone (silver sandstone of the cold desert) go.
	local ores = {}
	for key, def in pairs(core.registered_ores) do
		local bl = def.biomes
		if type(bl) == "string" then bl = {bl} end
		local drop = false
		if type(bl) == "table" and next(bl) then
			local nl = {}
			for _, b in ipairs(bl) do
				if not (type(b) == "string" and MTG[b]) then nl[#nl + 1] = b end
			end
			def.biomes = #nl > 0 and nl or nil
			drop = #nl == 0 and def.ore_type == "stratum"
		end
		if not drop then ores[#ores + 1] = {key = key, def = def} end
	end
	table.sort(ores, function(a, b)
		local na, nb = type(a.key) == "number", type(b.key) == "number"
		if na ~= nb then return na end
		if na then return a.key < b.key end
		return tostring(a.key) < tostring(b.key)
	end)
	core.clear_registered_biomes()
	core.clear_registered_decorations()
	core.clear_registered_ores()
	P.register(sea)
	for _, e in ipairs(keep) do core.register_decoration(e.def) end
	for _, e in ipairs(ores) do core.register_ore(e.def) end
end

return P
