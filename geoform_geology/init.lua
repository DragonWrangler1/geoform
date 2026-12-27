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
