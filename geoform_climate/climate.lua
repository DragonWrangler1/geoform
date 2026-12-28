-- geoform_climate/climate.lua
-- Climate from geography, computed on the pregenerated grid.
--
-- Rainfall: moist air comes in from the sea with the prevailing wind and is
-- carried across the map (semi-Lagrangian, upwind order) on a coarser copy
-- of the grid. Over the sea it picks up moisture again. Over land it loses
-- some all the time (rain away from the coast), and much more where the
-- ground rises under it (orographic rain on windward slopes). Descending
-- air on lee slopes rains very little, so ranges cast rain shadows and
-- interiors far from the sea are dry. With westerlies the wind always
-- blows from the west (towards the east), and a second, weaker flow brings moisture
-- from the equator side and the west: from the south-west north of the
-- equator, from the north-west south of it. Towards the poles a third flow
-- brings moisture from the polar seas (from the north in the north, the
-- south in the south), growing with latitude.
--
-- Temperature: by latitude (cold at both poles), with gentle large-scale
-- variation.
-- The mapgen applies the drop with altitude per node.
--
-- Rainfall weights the river flow (wet regions get bigger rivers and more
-- erosion) and becomes biome humidity; temperature becomes biome heat.

local M = {}

local floor, ceil, max, min, exp, log, sqrt = math.floor, math.ceil, math.max,
	math.min, math.exp, math.log, math.sqrt
local sin, cos, rad = math.sin, math.cos, math.rad

-- Grid cells per coarse climate cell: 120 nodes (4 cells of 30 nodes), set
-- from the cell size in setup.
local F = 4

-- Coarse grid, wind and sweep order are set up once per world.
local ctx

-- A wind: the direction the air moves and the upwind-first sweep order.
-- It blows FROM `from` (compass: 0 = north, 90 = east, ...). Grid +x is
-- east, +y (rows) is north.
local function wind(Xc, Yc, from)
	local a = rad(from)
	local vx, vy = -sin(a), -cos(a) -- direction the air moves
	local order = {}
	for i = 1, Xc * Yc do order[i] = i end
	local key = {}
	for i = 1, Xc * Yc do
		local x = (i - 1) % Xc
		local y = (i - 1 - x) / Xc
		key[i] = x * vx + y * vy
	end
	table.sort(order, function(a1, b1) return key[a1] < key[b1] end)
	return {vx = vx, vy = vy, order = order}
end

local function setup(X, Y, p)
	F = max(1, floor(120 / (p.cell or 30) + 0.5))
	local Xc, Yc = ceil(X / F), ceil(Y / F)
	local w = wind(Xc, Yc, p.wind_from)
	ctx = {X = X, Y = Y, Xc = Xc, Yc = Yc, vx = w.vx, vy = w.vy, order = w.order,
		E = {}, Q = {}, P = {}, T = {}, p = p}
	if p.westerlies then
		-- moist air also reaches each half of the map from the equator side
		-- and the west: from the south-west north of the equator, from the
		-- north-west south of it
		ctx.sw, ctx.nw = wind(Xc, Yc, 225), wind(Xc, Yc, 315)
		-- and towards the poles, from the polar seas: from the north in the
		-- north, from the south in the south
		ctx.fn, ctx.fs = wind(Xc, Yc, 0), wind(Xc, Yc, 180)
		ctx.P2, ctx.P3, ctx.P4, ctx.P5 = {}, {}, {}, {}
	end
	return ctx
end

-- Bilinear sample of coarse array A at fractional coarse coords (x, y);
-- `out` is returned outside the grid.
local function sample(A, Xc, Yc, x, y, out)
	if x < 0 or y < 0 or x > Xc - 1 or y > Yc - 1 then return out end
	local x0, y0 = floor(x), floor(y)
	local fx, fy = x - x0, y - y0
	local x1, y1 = min(x0 + 1, Xc - 1), min(y0 + 1, Yc - 1)
	local r0, r1 = y0 * Xc + 1, y1 * Xc + 1
	local a = A[r0 + x0] + (A[r0 + x1] - A[r0 + x0]) * fx
	local b = A[r1 + x0] + (A[r1 + x1] - A[r1 + x0]) * fx
	return a + (b - a) * fy
end

-- Relative rainfall per grid cell (mean over land = 1) for this DEM.
-- `out` is filled and returned. Cheap enough to call every erosion step.
-- Releases the working tables of M.start (once the grid is made).
function M.finish()
	ctx = nil
end

function M.rain(dem, sea, p, out)
	local X, Y = dem.X, dem.Y
	local c = ctx
	if not c or c.X ~= X or c.Y ~= Y or c.p ~= p then c = setup(X, Y, p) end
	local Xc, Yc = c.Xc, c.Yc
	local E, Q, P = c.E, c.Q, c.P
	local nc = Xc * Yc

	-- Coarse land height above sea (sea surface counts as 0), and land share.
	for i = 1, nc do E[i] = 0; Q[i] = 0 end
	local L = c.T -- land fraction per coarse cell
	for i = 1, nc do L[i] = 0 end
	local colk = c.colk
	if not colk then
		colk = {}
		for x = 0, X - 1 do colk[x] = floor(x / F) end
		c.colk = colk
	end
	for y = 0, Y - 1 do
		local row = y * X
		local crow = floor(y / F) * Xc + 1
		for x = 0, X - 1 do
			local h = dem[row + x + 1] - sea
			local k = crow + colk[x]
			if h > 0 then
				E[k] = E[k] + h
				L[k] = L[k] + 1
			end
			Q[k] = Q[k] + 1
		end
	end
	for i = 1, nc do
		E[i] = E[i] / Q[i]
		L[i] = L[i] / Q[i]
		Q[i] = 1
	end

	-- Sweep downwind. Each cell takes the air from 2 coarse cells upwind
	-- (far enough that all 4 cells sampled were already computed).
	local step = 2
	local stepn = step * F * p.cell -- nodes travelled per step
	local r0 = p.inland_loss * stepn / 1000          -- background rain-out
	local recover = 1 - exp(-p.sea_recovery * stepn / 1000)
	local kor = p.orographic                          -- per node of rise
	local function sweep(vx, vy, order, P)
		for n = 1, nc do
			local i = order[n]
			local x = (i - 1) % Xc
			local y = (i - 1 - x) / Xc
			local ux, uy = x - vx * step, y - vy * step
			local q = sample(Q, Xc, Yc, ux, uy, 1)
			local eu = sample(E, Xc, Yc, ux, uy, 0)
			local land = L[i]
			local rise = E[i] - eu
			local pr
			if rise > 0 then
				pr = r0 + kor * rise
			else
				-- sinking air warms and dries: little rain on lee slopes
				pr = r0 * max(0.5, 1 + rise / p.lee_drying)
			end
			pr = min(pr * land, 0.9) * q
			q = q - pr
			-- the sea gives the air its moisture back; land returns a little
			-- (evaporation from soil, plants and lakes)
			q = q + (1 - q) * recover * ((1 - land) + p.land_recycling * land)
			Q[i] = q
			P[i] = pr / stepn * 1000
		end
	end
	sweep(c.vx, c.vy, c.order, P)
	if p.westerlies then
		-- Westerlies everywhere, plus moisture from the equator side and the
		-- west: from the south-west in the north, the north-west in the
		-- south (blended across the equator).
		local P2, P3 = c.P2, c.P3
		for i = 1, nc do Q[i] = 1 end
		sweep(c.sw.vx, c.sw.vy, c.sw.order, P2)
		for i = 1, nc do Q[i] = 1 end
		sweep(c.nw.vx, c.nw.vy, c.nw.order, P3)
		local P4, P5 = c.P4, c.P5
		for i = 1, nc do Q[i] = 1 end
		sweep(c.fn.vx, c.fn.vy, c.fn.order, P4)
		for i = 1, nc do Q[i] = 1 end
		sweep(c.fs.vx, c.fs.vy, c.fs.order, P5)
		local ks, kp = p.secondary_rain, p.polar_rain
		for y = 0, Yc - 1 do
			local t = 2 * y / max(1, Yc - 1) - 1 -- -1 south edge .. 1 north edge
			local wn = t <= -0.1 and 0 or t >= 0.1 and 1 or (t + 0.1) / 0.2
			wn = wn * wn * (3 - 2 * wn)
			-- the polar flow: none near the equator, growing towards the pole
			local u = t < 0 and -t or t
			local wp = u <= 0.2 and 0 or (u - 0.2) / 0.8
			wp = wp * wp * (3 - 2 * wp)
			local Pp = t >= 0 and P4 or P5
			for x = 0, Xc - 1 do
				local i = y * Xc + x + 1
				P[i] = P[i] + ks * (wn * P2[i] + (1 - wn) * P3[i]) + kp * wp * Pp[i]
			end
		end
	end

	-- Smooth (box blur, radius 2, twice) to remove streaks along the wind.
	local tmp = c.T
	for _ = 1, 2 do
		for y = 0, Yc - 1 do
			local r = y * Xc
			for x = 0, Xc - 1 do
				local s, k = 0, 0
				for dx = max(0, x - 2), min(Xc - 1, x + 2) do s = s + P[r + dx + 1]; k = k + 1 end
				tmp[r + x + 1] = s / k
			end
		end
		for y = 0, Yc - 1 do
			for x = 0, Xc - 1 do
				local s, k = 0, 0
				for dy = max(0, y - 2), min(Yc - 1, y + 2) do s = s + tmp[dy * Xc + x + 1]; k = k + 1 end
				P[y * Xc + x + 1] = s / k
			end
		end
	end

	-- Back to the full grid; normalise so land averages 1.
	out = out or {}
	out.X, out.Y = X, Y
	local sum, nland = 0, 0
	-- (sample() inlined, with the per-column part worked out once)
	local cols = c.cols
	if not cols then
		cols = {ok = {}, x0 = {}, x1 = {}, fx = {}}
		for x = 0, X - 1 do
			local cx = (x + 0.5) / F - 0.5
			local x0 = floor(cx)
			cols.ok[x] = not (cx < 0 or cx > Xc - 1)
			cols.x0[x], cols.x1[x], cols.fx[x] = x0, min(x0 + 1, Xc - 1), cx - x0
		end
		c.cols = cols
	end
	local cok, cx0, cx1, cfx = cols.ok, cols.x0, cols.x1, cols.fx
	for y = 0, Y - 1 do
		local cy = (y + 0.5) / F - 0.5
		local yok = not (cy < 0 or cy > Yc - 1)
		local y0 = floor(cy)
		local fy = cy - y0
		local y1 = min(y0 + 1, Yc - 1)
		local r0, r1 = y0 * Xc + 1, y1 * Xc + 1
		for x = 0, X - 1 do
			local i = y * X + x + 1
			local v = 0
			if yok and cok[x] then
				local x0, x1, fx = cx0[x], cx1[x], cfx[x]
				local a = P[r0 + x0] + (P[r0 + x1] - P[r0 + x0]) * fx
				local b = P[r1 + x0] + (P[r1 + x1] - P[r1 + x0]) * fx
				v = a + (b - a) * fy
			end
			out[i] = v
			if dem[i] > sea then sum = sum + v; nland = nland + 1 end
		end
	end
	local norm = nland > 0 and sum > 0 and nland / sum or 1
	for i = 1, X * Y do
		local v = out[i] * norm
		out[i] = v < p.min_rain and p.min_rain or v
	end
	return out
end

-- Biome heat (before altitude) and humidity per grid cell.
function M.biome_maps(dem, rain, sea, p)
	local X, Y = dem.X, dem.Y
	local noise = ValueNoiseMap({
		offset = 0, scale = 1, seed = p.seed + 77,
		-- (7500 nodes, 250 cells of 30 nodes)
		spread = {x = 7500 / (p.cell or 30), y = 7500 / (p.cell or 30), z = 7500 / (p.cell or 30)},
		octaves = 3, persistence = 0.5,
		lacunarity = 2,
	}, {x = X, y = Y, z = 1}):get_2d_map_flat({x = 0, y = 0})
	local heat, hum = {}, {}
	local mean, grad, var = p.heat_mean, p.heat_gradient, p.heat_variation
	for y = 0, Y - 1 do
		local lat
		if p.polar then
			-- the map spans pole to pole: warmest along the middle (the
			-- equator), cold towards both the north and south edges, with
			-- the cosine shape of sunlight (mild tropics, fast change at
			-- mid latitudes)
			local u = math.abs(2 * y / max(1, Y - 1) - 1)
			lat = mean - grad / 2 + grad * math.cos(u * math.pi / 2)
		else
			-- north (+y) is colder
			lat = mean + grad * (0.5 - y / max(1, Y - 1))
		end
		for x = 0, X - 1 do
			local i = y * X + x + 1
			heat[i] = lat + var * noise[i]
			if dem[i] > sea then
				-- half the average rain = 28 (dry grassland, desert edge),
				-- a quarter = 6 (desert); double = 72 (forest)
				hum[i] = 50 + 22 * log(max(rain[i], 0.03)) / log(2)
			else
				hum[i] = 75
			end
			if hum[i] < 2 then hum[i] = 2 elseif hum[i] > 100 then hum[i] = 100 end
		end
	end
	return heat, hum
end

return M
