-- geoform/mapgen_features.lua
-- Waterfall reports for geoform_waterfalls. Loaded by mapgen.lua, which
-- passes its shared column arrays in C.

return function(C)
	local H, WS, GEO = C.H, C.WS, C.GEO
	local BD, SEA, NOWATER = C.BD, C.SEA, C.NOWATER
	local floor, band = math.floor, bit.band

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

	return {FALLS = FALLS, find_falls = find_falls}
end
