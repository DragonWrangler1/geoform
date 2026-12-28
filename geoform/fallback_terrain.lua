-- geoform/fallback_terrain.lua
-- A simple terrain source, used when no terrain source mod (such as
-- geoform_plates) is enabled: noise continents with mountain ranges, worn
-- hill country and plains, which the erosion then turns into a landscape.
-- It has no plates, plate history or volcanoes, so features that follow
-- them (the plates overlay and cycle phase, rifts and volcanic rock,
-- earthquakes, lava creeks, atolls) have nothing to work with. See geoform.register_terrain_source
-- (init.lua) for the fields it returns.

local floor, sqrt, abs, min = math.floor, math.sqrt, math.abs, math.min

local function smoothstep(a, b, x)
	local t = (x - a) / (b - a)
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	return t * t * (3 - 2 * t)
end

local function noise(X, Y, seed, spread, octaves, persistence)
	return ValueNoiseMap({
		offset = 0, scale = 1, seed = seed,
		spread = {x = spread, y = spread, z = spread},
		octaves = octaves, persistence = persistence, lacunarity = 2, flags = "eased",
	}, {x = X, y = Y, z = 1}):get_2d_map_flat({x = 0, y = 0})
end

local LAND_SHARE = 0.38 -- of the map

return {
	name = "noise continents",
	generate = function(ctx)
		local X, Y = ctx.X, ctx.Y
		local N = X * Y
		local VS = ctx.vscale
		local RS = ctx.relief_scale * VS
		local C = 1 / ctx.cell -- grid cells per node
		local sd = ctx.seed
		local ncont = noise(X, Y, sd + 501, 9000 * C, 6, 0.55)  -- continents
		local nridge = noise(X, Y, sd + 502, 2600 * C, 4, 0.5) -- range crests
		local nbelt = noise(X, Y, sd + 503, 7000 * C, 3, 0.5)  -- where ranges are
		local nhill = noise(X, Y, sd + 504, 900 * C, 3, 0.5)   -- hills
		local nplain = noise(X, Y, sd + 505, 6000 * C, 3, 0.5) -- plains

		-- continent value, sunk towards the map edge (ocean all round)
		local v = {}
		for i = 1, N do
			local x, y = (i - 1) % X, floor((i - 1) / X)
			local e = min(x, X - 1 - x, y, Y - 1 - y) / X
			v[i] = ncont[i] - (1 - smoothstep(0, 0.15, e)) * 1.2
		end
		-- sea level at the value that leaves LAND_SHARE of the map dry
		local sample = {}
		for i = 1, N, 7 do sample[#sample + 1] = v[i] end
		table.sort(sample)
		local thr = sample[floor(#sample * (1 - LAND_SHARE)) + 1]

		local base, static, active, old, intra, relict, young = {}, {}, {}, {}, {}, {}, {}
		local plain, relict_m, cont, geo, plate = {}, {}, {}, {}, {}
		for i = 1, N do
			local d = v[i] - thr
			local c = smoothstep(-0.04, 0.04, d)
			cont[i] = c
			-- deeper sea further out, land a little above sea level
			local ocean = -(38 + 95 * sqrt(smoothstep(0, 0.5, -d)))
			local land = 28 + 22 * nhill[i]
			base[i] = (ocean + (land - ocean) * c) * VS
			-- ranges: sharpened ridged noise in belts, away from the coast
			local inland = smoothstep(0.02, 0.25, d)
			local belt = smoothstep(0, 0.5, nbelt[i])
			local r = 1 - abs(nridge[i])
			active[i] = 1100 * r * r * r * belt * inland * RS
			-- worn hill country between the belts, plains elsewhere
			local hr = 1 - abs(nhill[i])
			old[i] = 100 * hr * hr * (1 - belt) * inland * RS
			plain[i] = smoothstep(0.1, 0.6, nplain[i]) * (1 - belt) * inland
			static[i], intra[i], relict[i], young[i], relict_m[i] = 0, 0, 0, 0, 0
			geo[i], plate[i] = 0, 1
		end
		ctx.log(("land at %.0f%% of the map, no plates"):format(LAND_SHARE * 100))
		return {
			base = base, static = static, active = active, old = old, intra = intra,
			relict = relict, young = young, plain = plain, relict_m = relict_m,
			cont = cont, geo = geo, plate = plate, volcanoes = {}, plates = {},
		}
	end,
}
