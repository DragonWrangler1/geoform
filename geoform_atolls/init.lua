-- geoform_atolls: old volcanoes in warm seas whose summit has sunk to about
-- sea level. The reef kept growing at the surface while they sank, so the
-- mapgen draws a ring of reef and islets round a lagoon (the volcano is
-- marked atoll = true in the grid's volcano list at pregeneration), and
-- this mod's mapgen script adds coral.

-- lowest biome heat at sea level where atolls form
local atoll_heat = geoform.world_setting("atoll_heat", 62)

geoform.register_pregen_step("atolls", "climate", function(ctx)
	local S, X, Y, heat = ctx.settings, ctx.X, ctx.Y, ctx.heat
	local sea, mdem = S.sea_level, ctx.model.dem
	local na = 0
	for _, v in ipairs(ctx.volcanoes) do
		if not v.active then
			local cx, cy = math.floor(v.x + 0.5), math.floor(v.y + 0.5)
			local rr = math.max(1, math.floor(v.r * 0.5))
			local top, ci = -1e9, nil
			for y = math.max(cy - rr, 0), math.min(cy + rr, Y - 1) do
				for x = math.max(cx - rr, 0), math.min(cx + rr, X - 1) do
					local i = y * X + x + 1
					if mdem[i] > top then top = mdem[i] end
				end
			end
			if cx >= 0 and cy >= 0 and cx < X and cy < Y then ci = cy * X + cx + 1 end
			-- (heat was stored +50)
			if ci and heat[ci] - 50 >= atoll_heat and top <= sea + 12 and top >= sea - 60 then
				v.atoll = true
				na = na + 1
				if na <= 5 then
					local ox = S.center and S.blocksize * X / 2 or 0
					local oz = S.center and S.blocksize * Y / 2 or 0
					ctx.log(("atoll at %d,%d"):format(v.x * S.blocksize - ox, v.y * S.blocksize - oz))
				end
			end
		end
	end
	ctx.log(("%d atolls"):format(na))
end)

core.register_mapgen_script(core.get_modpath("geoform_atolls") .. "/mapgen.lua")
