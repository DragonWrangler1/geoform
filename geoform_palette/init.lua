-- geoform_palette: Geoform's own biome set for Minetest Game.
-- Applied through geoform.register_biome_set, so it is in place before
-- Geoform's biome control reads the biomes.

local modpath = core.get_modpath("geoform_palette")

geoform.register_biome_set(function()
	local PAL = dofile(modpath .. "/palette.lua")
	local ok, why = PAL.applies()
	if not ok then
		core.log("warning", "[geoform_palette] Biome palette not used: " .. why)
		return
	end
	PAL.apply(geoform.settings.sea_level)
	-- feature mods that need the palette (geoform_autumn) check this
	geoform.palette_applied = true
	core.log("action", "[geoform_palette] Biome palette: Minetest Game's biomes replaced")
end)
