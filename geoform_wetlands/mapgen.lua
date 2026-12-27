-- geoform_wetlands, in the mapgen threads: marshes. On floodplains, low
-- coasts and deltas (the grid's marsh map) the ground gets shallow pools,
-- oxbow lakes, and on deltas branching channels at sea level. Done in a
-- column pass, by lowering the column heights and setting a water level
-- before the fill, so soil, caves and water all follow. Reeds and lilies
-- are added in a feature pass.

if not core.settings:get_bool("geoform_marshes", true) then return end

local M = geoform.mapgen
local T, rnd, resolve = M.grid, M.rnd, M.resolve
local floor, band = math.floor, bit.band
local c_air = core.CONTENT_AIR
local H, WS, GEO, SEA, NOWATER -- (set by the first column pass)

local c_reed, c_lily
for _, n in ipairs({"default:papyrus", "mcl_core:reeds"}) do c_reed = c_reed or resolve(n) end
for _, n in ipairs({"flowers:waterlily_waving", "flowers:waterlily", "mcl_flowers:waterlily"}) do
	c_lily = c_lily or resolve(n)
end
local WETB, DELB, HT = {}, {}, {}
local MARSH = {} -- per bordered column: 0, 1 = pool, 2 = channel
local marsh_maps, marsh_bx, mbuf1, mbuf2 = nil, nil, {}, {}
local any_marsh = false

-- Oxbow lakes: in some 48-node cells of the floodplain, a crescent of
-- water (part of a ring 7 to 13 nodes across, 2 to 3 wide), wholly
-- inside its cell so neighbouring chunks agree.
local OXC = 48
local function oxbow(x, z)
	local cx, cz = floor(x / OXC), floor(z / OXC)
	if rnd(cx, cz, 401) > 0.45 then return false end
	local ox = cx * OXC + 14 + rnd(cx, cz, 402) * 20
	local oz = cz * OXC + 14 + rnd(cx, cz, 403) * 20
	local r = 7 + rnd(cx, cz, 404) * 6
	local w = 1 + rnd(cx, cz, 405) * 0.6
	local dx, dz = x - ox, z - oz
	local d = math.sqrt(dx * dx + dz * dz)
	if d < r - w or d > r + w then return false end
	-- the open side of the crescent faces a random way
	local a = math.atan2(dz, dx) - rnd(cx, cz, 406) * 6.2832
	a = (a + 9.4248) % 6.2832 - 3.1416
	return a > -1.9 and a < 1.9
end

local function marsh_prepass(x0, z0, bx, bz)
	local nb = bx * bz
	for j = 1, nb do MARSH[j] = 0 end
	if not T.wetness(x0, z0, bx, bz, WETB, DELB) then return false end
	if marsh_bx ~= bx then
		marsh_bx = bx
		local size = {x = bx, y = bz, z = 1}
		marsh_maps = {
			ValueNoiseMap({offset = 0, scale = 1, spread = {x = 9, y = 9, z = 9},
				seed = 77101 + T.seed_offset, octaves = 2, persistence = 0.5, lacunarity = 2.0}, size),
			ValueNoiseMap({offset = 0, scale = 1, spread = {x = 70, y = 70, z = 70},
				seed = 50923 + T.seed_offset, octaves = 2, persistence = 0.4, lacunarity = 2.0}, size),
		}
	end
	local p2 = {x = x0, y = z0}
	marsh_maps[1]:get_2d_map_flat(p2, mbuf1)
	marsh_maps[2]:get_2d_map_flat(p2, mbuf2)
	for j = 1, nb do HT[j] = floor(H[j]) end
	local any = false
	for zz = 1, bz - 2 do
		for xx = 1, bx - 2 do
			local j = zz * bx + xx + 1
			local m, dl = WETB[j], DELB[j]
			local t = HT[j]
			local ws = WS[j]
			if (m > 0.05 or dl > 0.5) and t >= SEA and (ws == NOWATER or floor(ws) <= t)
					and band(GEO[j], 128) == 0 then
				local ch = mbuf2[j]
				if dl > 0.5 and t <= SEA + 2 and ch < 0.06 and ch > -0.06 then
					-- delta channel, open to the sea
					H[j] = SEA - 2
					MARSH[j] = 2
					any = true
				elseif m > 0.3 and HT[j - 1] >= t and HT[j + 1] >= t and HT[j - bx] >= t
						and HT[j + bx] >= t and oxbow(x0 + xx, z0 + zz) then
					-- an oxbow lake: a crescent, two deep, left by a
					-- meander the river cut off
					H[j] = t - 2
					WS[j] = t + 0.5
					MARSH[j] = 1
					any = true
				elseif m > 0.05 and mbuf1[j] > 0.62 - 0.55 * m and HT[j - 1] >= t and HT[j + 1] >= t
						and HT[j - bx] >= t and HT[j + bx] >= t then
					-- a pool one node deep, held in by the ground around it
					H[j] = t - 1
					WS[j] = t + 0.5
					MARSH[j] = 1
					any = true
				end
			end
		end
	end
	return any
end

M.register_column_pass(function(ctx)
	H, WS, GEO, SEA, NOWATER = ctx.H, ctx.WS, ctx.GEO, ctx.sea, ctx.nowater
	any_marsh = marsh_prepass(ctx.x0, ctx.z0, ctx.bx, ctx.bz)
end)

-- Lilies on some pools, reeds on the ground beside marsh water.
local function marsh_plants(data, minp, maxp, emin, ystride, zstride, bx, TOP, WL, CARVED, BD)
	local ci = 0
	local y0, y1 = minp.y, maxp.y
	for z = minp.z, maxp.z do
		for x = minp.x, maxp.x do
			ci = ci + 1
			local bi = (z - minp.z + BD) * bx + (x - minp.x) + BD + 1
			local mk = MARSH[bi]
			local top, wl = TOP[ci], WL[ci]
			if mk == 1 then
				if c_lily and wl + 1 >= y0 and wl + 1 <= y1 and rnd(x, z, 901) < 0.12 then
					local v = (z - emin.z) * zstride + (wl + 1 - emin.y) * ystride + (x - emin.x) + 1
					if data[v] == c_air then data[v] = c_lily end
				end
			elseif mk == 0 and c_reed and not CARVED[ci] and wl <= top
					and (MARSH[bi - 1] > 0 or MARSH[bi + 1] > 0
					or MARSH[bi - bx] > 0 or MARSH[bi + bx] > 0)
					and rnd(x, z, 902) < 0.35 then
				local hgt = 2 + floor(rnd(x, z, 903) * 2)
				local v = (z - emin.z) * zstride + (top + 1 - emin.y) * ystride + (x - emin.x) + 1
				for y = top + 1, top + hgt do
					if y >= y0 and y <= y1 and data[v] == c_air then data[v] = c_reed end
					v = v + ystride
				end
			end
		end
	end
end

M.register_feature_pass(function(ctx)
	if any_marsh and ctx.minp.y <= ctx.top_max + 1 then
		marsh_plants(ctx.data, ctx.minp, ctx.maxp, ctx.emin, ctx.ystride, ctx.zstride, ctx.bx,
			ctx.top, ctx.water, ctx.carved, ctx.bd)
	end
end, 10)
