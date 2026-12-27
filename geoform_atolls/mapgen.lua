-- geoform_atolls, in the mapgen threads: coral on atoll reefs. On the
-- lagoon floor and reef front (grid flag 32), from 2 to 14 nodes under
-- water, the sand is partly coral blocks and rooted corals.

local M = geoform.mapgen
local rnd, resolve = M.rnd, M.resolve
local floor, band = math.floor, bit.band

local CORAL_BLOCKS, CORAL_PLANTS = {}, {}
for _, n in ipairs({"default:coral_brown", "default:coral_orange", "default:coral_skeleton",
		"mcl_ocean:tube_coral_block", "mcl_ocean:brain_coral_block", "mcl_ocean:fire_coral_block",
		"mcl_ocean:horn_coral_block", "mcl_ocean:bubble_coral_block"}) do
	local c = resolve(n)
	if c then CORAL_BLOCKS[#CORAL_BLOCKS + 1] = c end
end
for _, n in ipairs({"default:coral_green", "default:coral_pink", "default:coral_cyan",
		"mcl_ocean:tube_coral", "mcl_ocean:brain_coral", "mcl_ocean:fire_coral",
		"mcl_ocean:horn_coral", "mcl_ocean:bubble_coral"}) do
	local c = resolve(n)
	if c then CORAL_PLANTS[#CORAL_PLANTS + 1] = c end
end

local function reef_corals(data, minp, maxp, emin, ystride, zstride, bx, TOP, WL, CARVED, GEO, BD, SEA)
	if #CORAL_BLOCKS == 0 and #CORAL_PLANTS == 0 then return end
	local ci = 0
	for z = minp.z, maxp.z do
		for x = minp.x, maxp.x do
			ci = ci + 1
			local bi = (z - minp.z + BD) * bx + (x - minp.x) + BD + 1
			local top, wl = TOP[ci], WL[ci]
			if band(GEO[bi], 32) ~= 0 and top >= minp.y and top <= maxp.y
					and top <= SEA - 2 and top >= SEA - 14 and wl > top and not CARVED[ci] then
				local r = rnd(x, z, 911)
				local v = (z - emin.z) * zstride + (top - emin.y) * ystride + (x - emin.x) + 1
				if r < 0.18 and #CORAL_PLANTS > 0 then
					data[v] = CORAL_PLANTS[1 + floor(rnd(z, x, 912) * #CORAL_PLANTS)]
				elseif r < 0.40 and #CORAL_BLOCKS > 0 then
					data[v] = CORAL_BLOCKS[1 + floor(rnd(z, x, 913) * #CORAL_BLOCKS)]
				end
			end
		end
	end
end

M.register_feature_pass(function(ctx)
	if ctx.minp.y > ctx.top_max then return end
	local GEO = ctx.GEO
	for j = 1, ctx.bx * (ctx.sz + 2 * ctx.bd) do
		if band(GEO[j], 32) ~= 0 then
			reef_corals(ctx.data, ctx.minp, ctx.maxp, ctx.emin, ctx.ystride, ctx.zstride, ctx.bx,
				ctx.top, ctx.water, ctx.carved, GEO, ctx.bd, M.grid.sea)
			return
		end
	end
end, 20)
