-- geoform_wetlands: river deltas and marshes.
-- At pregeneration, some large rivers build a delta out into a shallow sea
-- (a grid feature), and a marsh map marks floodplains, low humid coasts
-- and delta fans. The mapgen then cuts shallow pools, oxbow lakes and
-- delta channels there and adds reeds and lilies (mapgen.lua).

local modpath = core.get_modpath("geoform_wetlands")
local W = dofile(modpath .. "/wetlands.lua")

-- share of the large rivers reaching the open sea that build a delta
local delta_share = geoform.world_setting("delta_share", 0.5)

local delta_mark -- delta fan cells, from the landscape step to the climate step

-- Deltas: after the glaciers, on the open ocean only (not lakes or basins
-- below sea level).
geoform.register_pregen_step("wetlands", "landscape", function(ctx)
	local S, X, Y = ctx.settings, ctx.X, ctx.Y
	delta_mark = {}
	local fmin = math.floor(2.5e6 / (S.blocksize * S.blocksize))
	local where = {}
	ctx.log(("%d deltas"):format(W.deltas(ctx.model, S.sea_level, fmin, delta_share, ctx.seed,
		delta_mark, where, S.blocksize, ctx.estuaries)))
	local off_x = S.center and S.blocksize * X / 2 or 0
	local off_z = S.center and S.blocksize * Y / 2 or 0
	for k = 1, math.min(#where, 5) do
		ctx.log(("delta at %d,%d"):format(where[k][1] * S.blocksize - off_x,
			where[k][2] * S.blocksize - off_z))
	end
	return true
end, 10)

-- The marsh map: wetness in the low 7 bits, bit 128 on a delta fan.
geoform.register_pregen_step("wetlands", "climate", function(ctx)
	local S, N = ctx.settings, ctx.X * ctx.Y
	local fbig = math.floor(1e6 / (S.blocksize * S.blocksize))
	local mark = delta_mark or {}
	local wet = W.wetlands(ctx.model, S.sea_level, fbig, ctx.hum, mark, S.vscale, S.blocksize)
	local nw = 0
	for i = 1, N do
		if wet[i] > 0.05 then nw = nw + 1 end
		wet[i] = math.floor(wet[i] * 127 + 0.5) + (mark[i] and 128 or 0)
	end
	ctx.maps.wet = ctx.pack(wet, 1, false)
	ctx.log(("wetlands: %d cells"):format(nw))
end)

core.register_mapgen_script(modpath .. "/mapgen.lua")
