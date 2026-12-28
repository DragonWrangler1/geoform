-- geoform_glaciers: valley glaciers of the last ice age. Ice builds up
-- above the snowline, flows down the valleys and carves them into U-shaped
-- troughs (with long lakes where they are overdeepened); troughs reaching
-- the coast flood into fjords, and glaciers that melted out on land leave
-- moraine ridges (flag 64 in geo, where the mapgen adds gravel and
-- boulders). Runs once, when a world's grid is pregenerated.

local glacial_valleys = dofile(core.get_modpath("geoform_glaciers") .. "/glaciers.lua")

geoform.register_pregen_step("glaciers", "landscape", function(ctx)
	if not ctx.heat then return false end
	local S = ctx.settings
	-- (the snowline as the mapgen's biomes have it)
	local chill = S.alpine_snow and (tonumber(ctx.conf.get("alpine_chill")) or 0.24) / S.vscale
		or ctx.chill
	local nt, nm = glacial_valleys(ctx.model, ctx.geo, ctx.heat, S.sea_level, chill, S.vscale, 64,
		{drop = 20, cell_area = (S.blocksize / 30) ^ 2, cell_width = 30 / S.blocksize})
	ctx.log(("glaciers: %d trough cells, %d moraines"):format(nt, nm))
	return true
end)

-- Erratic boulders on the moraines, in the mapgen threads.
core.register_mapgen_script(core.get_modpath("geoform_glaciers") .. "/mapgen.lua")
