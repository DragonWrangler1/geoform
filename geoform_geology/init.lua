-- geoform_geology: bedrock layers and ore veins that follow the plate
-- history (geology.lua). At pregeneration the grid gets a rock province
-- per cell (rock map: low 3 bits the province, high 5 bits its strength,
-- 0..31); the mapgen threads lay each province's beds and veins.

local modpath = core.get_modpath("geoform_geology")
-- the share of the game's own scattered metal ores (and coal) that is
-- kept, so the province veins decide where ore is
local share = geoform.world_setting("scattered_ore_share", 0.25)

local function smoothstep(a, b, x)
	local t = (x - a) / (b - a)
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	return t * t * (3 - 2 * t)
end

-- The rock provinces, from the terrain source's crust and uplift.
geoform.register_pregen_step("rock_provinces", "maps", function(ctx)
	local S = ctx.settings
	local band = bit.band
	local RS = S.relief_scale * S.vscale
	local tec = ctx.terrain
	local tgeo, cont, mdem = tec.geo, tec.cont, ctx.model.dem
	local active, intra, old, relict = tec.active, tec.intra, tec.old, tec.relict
	local relict_m, plain = tec.relict_m, tec.plain
	local sea = S.sea_level
	local rock, count = {}, {[0] = 0, 0, 0, 0, 0, 0, 0}
	for i = 1, ctx.X * ctx.Y do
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
	ctx.maps.rock = ctx.pack(rock, 1, false)
	ctx.log(("rock provinces: craton %d, basin %d, young belt %d, old belt %d, rift %d, volcanic %d, oceanic %d")
		:format(count[0], count[1], count[2], count[3], count[4], count[5], count[6]))
end, 10)

-- Rock hardness: how easily rivers wear the ground down, from the same
-- crust classes as the rock provinces, on the starting landscape. Cratons
-- (granite and gneiss), old mountain belts and lava fields are hard,
-- sedimentary basins and rifts soft. Narrow bands of harder rock (dikes,
-- resistant beds) run through the mountain belts and cratons: rivers cut
-- gorges through them and fall over them, and they stand out as ridges.
local hardness = geoform.world_setting("rock_hardness", 1.0)
if hardness > 0 then
	geoform.register_pregen_step("rock_hardness", "crust", function(ctx)
		local S = ctx.settings
		local band = bit.band
		local RS = S.relief_scale * S.vscale
		local tec, dem, erod = ctx.terrain, ctx.dem, ctx.erodibility
		local tgeo, cont = tec.geo, tec.cont
		local active, intra, old, relict = tec.active, tec.intra, tec.old, tec.relict
		local relict_m, plain = tec.relict_m, tec.plain
		local sea = S.sea_level
		local X, Y = ctx.X, ctx.Y
		local C = 1 / S.blocksize -- grid cells per node
		local ribs = ValueNoiseMap({offset = 0, scale = 1, seed = ctx.seed % 65536 + 6271,
			spread = {x = 1400 * C, y = 1400 * C, z = 1400 * C}, octaves = 3,
			persistence = 0.5, lacunarity = 2, flags = "eased"},
			{x = X, y = Y, z = 1}):get_2d_map_flat({x = 0, y = 0})
		local sum, nland = 0, 0
		for i = 1, X * Y do
			local g = tgeo[i]
			local young = (active[i] + 0.5 * intra[i]) / RS
			local worn = (old[i] + relict[i]) / RS
			local k = 1
			local banded = 0
			if cont[i] <= 0.5 and dem[i] < sea then
				k = 1 -- sea floor
			elseif band(g, 4) ~= 0 then
				k = 1.3 -- rift: broken rock and young sediment
			elseif band(g, 1) ~= 0 then
				k = 0.6 -- lava fields
			elseif young > 50 then
				-- young mountain belt: folded beds of all kinds
				k = 0.9
				banded = smoothstep(50, 250, young)
			elseif worn > 30 or relict_m[i] > 0.4 then
				k = 0.7 -- old mountain belt: metamorphic rock
				banded = 1
			elseif band(g, 128) ~= 0 or plain[i] > 0.25 or dem[i] - sea < 40 * S.vscale then
				k = 1.5 -- sedimentary basin
			else
				k = 0.75 -- craton: granite and gneiss
				banded = 0.6
			end
			if banded > 0 then
				-- (ridged noise: narrow bands where it crosses zero)
				local r = 1 - math.abs(ribs[i]) * 6
				if r > 0 then k = k * (1 - 0.6 * banded * r) end
			end
			-- (scaled toward 1 by the setting)
			k = 1 + (k - 1) * hardness
			erod[i] = erod[i] * k
			if dem[i] >= sea then sum, nland = sum + k, nland + 1 end
		end
		ctx.log(("rock hardness: mean erodibility on land %.2f"):format(sum / math.max(nland, 1)))
	end)
end

-- Ore follows the rock provinces: the game's own scattered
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
	if share >= 1 then return end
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
	core.log("action", ("[geoform_geology] Province ores: %d of the game's scattered ores thinned to %d%%")
		:format(n, math.floor(share * 100 + 0.5)))
end)

core.ipc_set("geoform_geology:modpath", modpath)
core.register_mapgen_script(modpath .. "/mapgen.lua")
