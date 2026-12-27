-- geoform/mapgen_features.lua
-- Surface features the mapgen adds on top of the terrain fill. Loaded by
-- mapgen.lua, which passes its shared column arrays and helpers in C.
--   marshes: pools and delta channels before the fill, reeds and lilies after
--   coral on atoll reefs
--   erratic boulders on moraines
--   waterfall reports, for the server's mist and sound

return function(C)
	local T, H, WS, GEO, TOP, WL, CARVED = C.T, C.H, C.WS, C.GEO, C.TOP, C.WL, C.CARVED
	local BD, SEA, NOWATER, rnd, resolve = C.BD, C.SEA, C.NOWATER, C.rnd, C.resolve
	local CONF, MSET = C.CONF, C.MSET
	local c_air, c_stone, c_gravel, c_snow = C.c_air, C.c_stone, C.c_gravel, C.c_snow
	local floor, ceil, band = math.floor, math.ceil, bit.band

	----------------------------------------------------------------------------
	-- Marshes (wetlands): on floodplains, low coasts and deltas the ground gets
	-- shallow pools, and on deltas branching channels at sea level. Done by
	-- lowering the column heights and setting a water level before the fill,
	-- so soil, caves and water all follow. Reeds and lilies are added after.
	----------------------------------------------------------------------------

	local WETLANDS = MSET.wetlands and CONF.get_bool("marshes", true)
	local c_reed, c_lily
	for _, n in ipairs({"default:papyrus", "mcl_core:reeds"}) do c_reed = c_reed or resolve(n) end
	for _, n in ipairs({"flowers:waterlily_waving", "flowers:waterlily", "mcl_flowers:waterlily"}) do
		c_lily = c_lily or resolve(n)
	end
	local WETB, DELB, HT = {}, {}, {}
	local MARSH = {} -- per bordered column: 0, 1 = pool, 2 = channel
	local marsh_maps, marsh_bx, mbuf1, mbuf2 = nil, nil, {}, {}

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

	-- Coral on atoll reefs: on the lagoon floor and reef front, from 2 to 14
	-- nodes under water, the sand is partly coral blocks and rooted corals.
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

	local function reef_corals(data, minp, maxp, emin, ystride, zstride, bx)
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

	-- Erratic boulders on moraines: one chance per 16x16 cell, placed only
	-- when the whole boulder fits in the chunk (so none is cut in half).
	local c_mossy
	for _, n in ipairs({"default:mossycobble", "mcl_core:mossycobble"}) do c_mossy = c_mossy or resolve(n) end
	local function moraine_boulders(data, minp, maxp, emin, ystride, zstride, bx)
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

	-- Waterfalls: where a column's water stands 4 or more nodes above a wet
	-- neighbour's, the water falls. The foot of the biggest fall in each 16x16
	-- cell is reported to the server (gennotify "geoform:falls"), which adds
	-- mist and sound there. Reported by the chunk that holds the foot, so
	-- stacked chunks don't report it twice.
	local FALLS = core.ipc_get("geoform:report_falls") == true -- (geoform_waterfalls)
	local function water_level(j)
		local w = WS[j]
		local t = floor(H[j])
		if w ~= NOWATER and floor(w) > t then return floor(w) end
		if t < SEA and band(GEO[j], 128) == 0 then return SEA end
		return nil
	end
	local fall_best = {}
	local function find_falls(minp, maxp, bx)
		local list, best = nil, fall_best
		for k in pairs(best) do best[k] = nil end
		for z = minp.z, maxp.z do
			local row = (z - minp.z + BD) * bx + BD + 1 - minp.x
			for x = minp.x, maxp.x do
				local j = row + x
				local wl = water_level(j)
				if wl then
					for _, n in ipairs({j - 1, j + 1, j - bx, j + bx}) do
						local wn = water_level(n)
						if wn and wl - wn >= 4 and wn >= minp.y and wn <= maxp.y then
							local key = floor(x / 16) * 4096 + floor(z / 16)
							local b = best[key]
							if not b or wl - wn > b.h then
								local nx = x + (n == j - 1 and -1 or n == j + 1 and 1 or 0)
								local nz = z + (n == j - bx and -1 or n == j + bx and 1 or 0)
								best[key] = {x = nx, y = wn, z = nz, h = wl - wn}
							end
						end
					end
				end
			end
		end
		for _, b in pairs(best) do
			list = list or {}
			list[#list + 1] = b
		end
		if list then core.save_gen_notify("geoform:falls", list) end
	end

	-- Lilies on some pools, reeds on the ground beside marsh water.
	local function marsh_plants(data, minp, maxp, emin, ystride, zstride, bx)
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

	return {
		WETLANDS = WETLANDS, marsh_prepass = marsh_prepass, marsh_plants = marsh_plants,
		reef_corals = reef_corals,
		moraine_boulders = moraine_boulders,
		FALLS = FALLS, find_falls = find_falls,
	}
end
