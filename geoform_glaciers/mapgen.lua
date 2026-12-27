-- geoform_glaciers, in the mapgen threads: erratic boulders on moraines
-- (grid flag 64), one chance per 16x16 cell, placed only when the whole
-- boulder fits in the chunk (so none is cut in half).

local M = geoform.mapgen
local rnd, resolve = M.rnd, M.resolve
local floor, ceil, band = math.floor, math.ceil, bit.band
local c_air = core.CONTENT_AIR
local c_stone = resolve("mapgen_stone")
local c_gravel = resolve("mapgen_gravel") or resolve("mapgen_sand") or resolve("mapgen_dirt") or c_stone
local c_snow = resolve("mapgen_snow")

local c_mossy
for _, n in ipairs({"default:mossycobble", "mcl_core:mossycobble"}) do c_mossy = c_mossy or resolve(n) end
local function moraine_boulders(data, minp, maxp, emin, ystride, zstride, bx, TOP, WL, CARVED, GEO, BD)
	for cz = minp.z, maxp.z, 16 do
		for cx = minp.x, maxp.x, 16 do
			if rnd(cx, cz, 921) < 0.45 then
				local x = cx + 3 + floor(rnd(cx, cz, 922) * 10)
				local z = cz + 3 + floor(rnd(cx, cz, 923) * 10)
				local ci = (z - minp.z) * (maxp.x - minp.x + 1) + (x - minp.x) + 1
				local bi = (z - minp.z + BD) * bx + (x - minp.x) + BD + 1
				local top = TOP[ci]
				local r = 1.2 + rnd(cx, cz, 924) * 1.6
				local cy = top + r * 0.5
				if band(GEO[bi], 64) ~= 0 and WL[ci] <= top and not CARVED[ci]
						and top - 1 >= minp.y and cy + r + 1 <= maxp.y then
					local mossy = c_mossy and rnd(cx, cz, 925) < 0.5
					local ri = ceil(r)
					for dz = -ri, ri do
						for dy = -ri, ri do
							for dx = -ri, ri do
								if dx * dx + dy * dy * 1.4 + dz * dz <= r * r then
									local y = floor(cy + dy)
									local v = (z + dz - emin.z) * zstride + (y - emin.y) * ystride
										+ (x + dx - emin.x) + 1
									local c = data[v]
									if c == c_air or c == c_gravel or (c_snow and c == c_snow) then
										data[v] = mossy and (rnd(x + dx, z + dz + y, 926) < 0.6 and c_mossy
											or c_stone) or c_stone
									end
								end
							end
						end
					end
				end
			end
		end
	end
end

M.register_feature_pass(function(ctx)
	if ctx.minp.y > ctx.top_max + 4 then return end
	local GEO = ctx.GEO
	for j = 1, ctx.bx * (ctx.sz + 2 * ctx.bd) do
		if band(GEO[j], 64) ~= 0 then
			moraine_boulders(ctx.data, ctx.minp, ctx.maxp, ctx.emin, ctx.ystride, ctx.zstride, ctx.bx,
				ctx.top, ctx.water, ctx.carved, GEO, ctx.bd)
			return
		end
	end
end, 40)
