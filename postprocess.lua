-- Final shaping of the eroded grid, before canyons and the maps are saved:
--   peak_cap        tall peaks only stand among other tall ground
--   shrink_lakes    very large lakes are partly drained (their outlet cut)
--   estuaries       large rivers meet the sea in a widening estuary
--   coastal_creeks  tiny streams that run straight into the sea are dropped
--   terminal_lakes  lakes in dry country shrink to what their rivers bring
--   inland_basins   ground below sea level that the sea does not reach
-- Directions (rivermapper): 1 = i+X, 2 = i+1, 3 = i-X, 4 = i-1, 0 = none.

local floor, max, min, exp, sqrt, log, abs = math.floor, math.max, math.min, math.exp, math.sqrt, math.log, math.abs

local P = {}

local function step(i, d, X)
	if d == 1 then return i + X elseif d == 2 then return i + 1
	elseif d == 3 then return i - X elseif d == 4 then return i - 1 end
end

-- Running-mean blur (edges clamped), separable, in place via tmp.
local function box_blur(a, tmp, X, Y, r)
	local inv = 1 / (2 * r + 1)
	for y = 0, Y - 1 do
		local row = y * X
		local s = 0
		for k = -r, r do s = s + a[row + min(max(k, 0), X - 1) + 1] end
		for x = 0, X - 1 do
			tmp[row + x + 1] = s * inv
			s = s + a[row + min(x + r + 1, X - 1) + 1] - a[row + max(x - r, 0) + 1]
		end
	end
	for x = 0, X - 1 do
		local s = 0
		for k = -r, r do s = s + tmp[min(max(k, 0), Y - 1) * X + x + 1] end
		for y = 0, Y - 1 do
			a[y * X + x + 1] = s * inv
			s = s + tmp[min(y + r + 1, Y - 1) * X + x + 1] - tmp[max(y - r, 0) * X + x + 1]
		end
	end
end

-- A peak may rise above the broad surrounding ground (a ~1.5 km blur) by
-- base + share * (that ground's height above the sea). Anything higher is
-- squashed smoothly (never more than soft nodes above the limit), so a
-- 600 node summit cannot stand alone among 200 node hills, while a crest
-- in a high massif is left alone.
function P.peak_cap(dem, X, Y, sea, VS, o)
	o = o or {}
	local base, share, soft = (o.base or 80) * VS, o.share or 0.6, (o.soft or 30) * VS
	local N = X * Y
	local E, tmp = {}, {}
	for i = 1, N do E[i] = max(dem[i], sea) end
	for _ = 1, 3 do box_blur(E, tmp, X, Y, o.radius or 16) end
	-- and a soft ceiling: summits level off towards ceil + ceil_soft
	local ceil, csoft = (o.ceil or 440) * VS + sea, (o.ceil_soft or 90) * VS
	if o.top then -- absolute level the summits approach
		csoft = o.ceil_soft or 150
		ceil = o.top - csoft
	end
	local n = 0
	for i = 1, N do
		local cap = E[i] + base + share * (E[i] - sea)
		if dem[i] > ceil then
			dem[i] = ceil + csoft * (1 - exp(-(dem[i] - ceil) / csoft))
		end
		local h = dem[i]
		if h > cap then
			dem[i] = cap + soft * (1 - exp(-(h - cap) / soft))
			n = n + 1
		end
	end
	return n
end

-- The sea floor levels off smoothly towards y = floor (never below it).
function P.depth_floor(dem, N, floor_y, soft)
	soft = soft or 40
	local s = floor_y + soft
	local n = 0
	for i = 1, N do
		local h = dem[i]
		if h < s then
			dem[i] = s - soft * (1 - exp(-(s - h) / soft))
			n = n + 1
		end
	end
	return n
end

-- Cut a channel from a lake's lowest cell (lo) along the flow route, so
-- its level drops from L to Lt: level across the old lake bed, then a
-- gentle fall through the outlet, until the ground (or water) downstream
-- is lower anyway.
local function carve_outlet(model, lo, L, Lt, sea)
	local dem, lakes, dirs = model.dem, model.lakes, model.dirs
	local X = dem.X
	local t = Lt - 0.5
	local j, k, n = lo, 0, 0
	while j and n < 8000 do
		local want = max(t - k * 0.04, sea - 1)
		local inlake = lakes[j] > L - 1.5 and lakes[j] > dem[j] + 0.5
		-- stop where the water surface (not just the ground) is lower: a
		-- lake below would otherwise hold it up
		local surf = lakes[j] > dem[j] and lakes[j] or dem[j]
		if not inlake and surf <= want then break end
		if dem[j] > want then dem[j] = want end
		if not inlake then
			if surf <= sea + 0.5 then break end -- the sea
			k = k + 1
		end
		j = step(j, dirs[j], X)
		n = n + 1
	end
end

-- Lakes larger than amax cells are lowered: the water level drops to the
-- level that leaves about amax cells under water (at most maxdrop lower),
-- by cutting a channel from the lake's lowest point through its outlet
-- until the ground downstream is lower anyway. The old lake bed becomes
-- dry land with the river running across it. Returns the lakes changed.
function P.shrink_lakes(model, amax, maxdrop, sea)
	local dem, lakes, dirs = model.dem, model.lakes, model.dirs
	local X, Y = dem.X, dem.Y
	local N = X * Y
	local seen = {}
	for i = 1, N do seen[i] = false end -- (a plain array, not a hash)
	local changed = 0
	local queue, cells, hs = {}, {}, {}
	for i0 = 1, N do
		local L = lakes[i0]
		if not seen[i0] and L > dem[i0] + 0.5 and L > sea + 0.5 then
			-- the lake: connected cells under the same surface
			local nq = 1
			queue[1] = i0
			seen[i0] = true
			local q = 1
			while q <= nq do
				local j = queue[q]; q = q + 1
				local x = (j - 1) % X
				local function try(k)
					-- (a chain of basins at nearly the same level is one lake)
					if not seen[k] and lakes[k] > dem[k] + 0.5 and math.abs(lakes[k] - L) < 1.5 then
						seen[k] = true
						nq = nq + 1
						queue[nq] = k
					end
				end
				if x > 0 then try(j - 1) end
				if x < X - 1 then try(j + 1) end
				if j > X then try(j - X) end
				if j <= N - X then try(j + X) end
			end
			if nq > amax then
				local lo, loh = queue[1], dem[queue[1]]
				for k = 1, nq do
					local h = dem[queue[k]]
					hs[k] = h
					if h < loh then lo, loh = queue[k], h end
				end
				for k = nq + 1, #hs do hs[k] = nil end
				table.sort(hs)
				local Lt = max(hs[amax], L - maxdrop, sea + 1)
				if Lt < L - 1 or Lt > hs[amax] + 0.5 then
					changed = changed + 1
					-- A basin too deep to drain far enough (its outlet would
					-- go below the sea) is partly filled instead, as rivers
					-- fill lakes with sediment: the shallow margin becomes a
					-- flat plain just above the water.
					if L - maxdrop <= sea + 1 and hs[amax] < sea + 1 then
						local fh = hs[amax]
						for q = 1, nq do
							local c = queue[q]
							if dem[c] >= fh and dem[c] < Lt + 0.6 then dem[c] = Lt + 0.6 end
						end
					end
					carve_outlet(model, lo, L, Lt, sea)
				end
			end
		end
	end
	return changed
end

-- Connected lakes (cells under one surface; a chain of basins at nearly the
-- same level is one lake). Calls fn(cells, n, L) for each.
local function each_lake(model, sea, fn)
	local dem, lakes = model.dem, model.lakes
	local X, Y = dem.X, dem.Y
	local N = X * Y
	local seen = {}
	for i = 1, N do seen[i] = false end -- (a plain array, not a hash)
	local queue = {}
	local abs = math.abs
	for i0 = 1, N do
		local L = lakes[i0]
		if not seen[i0] and L > dem[i0] + 0.5 and L > sea + 0.5 then
			local nq = 1
			queue[1] = i0
			seen[i0] = true
			local q = 1
			while q <= nq do
				local j = queue[q]; q = q + 1
				local x = (j - 1) % X
				local k
				k = j - 1
				if x > 0 and not seen[k] and lakes[k] > dem[k] + 0.5 and abs(lakes[k] - L) < 1.5 then
					seen[k] = true; nq = nq + 1; queue[nq] = k
				end
				k = j + 1
				if x < X - 1 and not seen[k] and lakes[k] > dem[k] + 0.5 and abs(lakes[k] - L) < 1.5 then
					seen[k] = true; nq = nq + 1; queue[nq] = k
				end
				k = j - X
				if j > X and not seen[k] and lakes[k] > dem[k] + 0.5 and abs(lakes[k] - L) < 1.5 then
					seen[k] = true; nq = nq + 1; queue[nq] = k
				end
				k = j + X
				if j <= N - X and not seen[k] and lakes[k] > dem[k] + 0.5 and abs(lakes[k] - L) < 1.5 then
					seen[k] = true; nq = nq + 1; queue[nq] = k
				end
			end
			local cells = {}
			for k = 1, nq do cells[k] = queue[k] end
			fn(cells, nq, L)
		end
	end
end

-- Lakes over geological time: the river leaving a lake cuts its outlet
-- down (stream power: deeper for a bigger river, ki * sqrt(flow)), and
-- the rivers feeding it bring sediment (ks * flow, in node-cells) that
-- builds deltas out from the shallow margins, so the lake shrinks. Small
-- lakes with big rivers fill up completely; large deep basins survive.
-- Returns lakes changed, lakes filled.
function P.lake_sediment(model, ks, ki, maxdrop, sea)
	local dem, flow = model.dem, model.rivers
	local changed, filled = 0, 0
	local todo = {}
	each_lake(model, sea, function(cells, n, L)
		local F, lo, loh = 0, cells[1], dem[cells[1]]
		for k = 1, n do
			local c = cells[k]
			if flow[c] > F then F = flow[c] end
			if dem[c] < loh then lo, loh = c, dem[c] end
		end
		todo[#todo + 1] = {cells, n, L, F, lo}
	end)
	for _, t in ipairs(todo) do
		local cells, n, L, F, lo = t[1], t[2], t[3], t[4], t[5]
		local cut = min(maxdrop, ki * sqrt(F))
		local Lt = max(L - cut, sea + 1)
		if Lt < L - 1 then carve_outlet(model, lo, L, Lt, sea) else Lt = L end
		-- deltas: fill the shallowest cells first, up to just above the water
		local wet, depth = {}, {}
		for k = 1, n do
			local c = cells[k]
			if dem[c] < Lt then wet[#wet + 1] = c end
		end
		table.sort(wet, function(a, b) return dem[a] > dem[b] end)
		local V = ks * F
		local used = 0
		for k = 1, #wet do
			local c = wet[k]
			local need = Lt + 0.6 - dem[c]
			if need > V then break end
			V = V - need
			dem[c] = Lt + 0.6
			used = k
		end
		if Lt < L - 1 or used > 0 then changed = changed + 1 end
		if used == #wet and #wet > 0 then filled = filled + 1 end
	end
	return changed, filled
end

-- Glacial erosion ("glacial buzzsaw"): above the snowline glaciers grind
-- summits down much faster than rivers can, so peaks rarely rise more than
-- a little above it. The snowline is where the biome heat, falling with
-- altitude (chill per node), reaches hg: low in cold regions, so mountains
-- there are lower; above the map in warm ones. heat: sea-level biome heat.
function P.glacial_buzzsaw(dem, heat, N, sea, chill, VS, o)
	o = o or {}
	local hg = o.snow_heat or 20
	local above = (o.above or 200) * VS -- how far peaks stand above the snowline
	local soft = (o.soft or 80) * VS
	local n = 0
	for i = 1, N do
		local ela = sea + (heat[i] - hg) / chill
		local top = ela + above
		local h = dem[i]
		if h > top then
			dem[i] = top + soft * (1 - exp(-(h - top) / soft))
			n = n + 1
		end
	end
	return n
end

-- Landslides: no slope can stay steeper than the strength of the rock
-- allows (threshold hillslopes). Every cell is held to at most
-- sc * distance above its neighbours (two chamfer passes of
-- h = min(h, neighbour + sc * d)); the excess slides away. Land only.
function P.landslides(dem, X, Y, sea, sc, cell)
	local d1, d2 = sc * cell, sc * cell * 1.4142
	local n = 0
	local function relax(i, j, d)
		local lim = dem[j] + d
		if dem[i] > lim and dem[i] > sea then dem[i] = max(lim, sea); n = n + 1 end
	end
	for _ = 1, 2 do
		for y = 1, Y - 2 do
			local r = y * X
			for x = 1, X - 2 do
				local i = r + x + 1
				relax(i, i - 1, d1); relax(i, i - X, d1)
				relax(i, i - X - 1, d2); relax(i, i - X + 1, d2)
			end
		end
		for y = Y - 2, 1, -1 do
			local r = y * X
			for x = X - 2, 1, -1 do
				local i = r + x + 1
				relax(i, i + 1, d1); relax(i, i + X, d1)
				relax(i, i + X + 1, d2); relax(i, i + X - 1, d2)
			end
		end
	end
	return n
end

-- The deep ocean squeezed into max_depth: depth d below the sea becomes
-- D * tanh(d / D), so shallow seas keep their depth and trenches, ridges
-- and the deepening of old sea floor all still show, just compressed.
function P.ocean_compress(dem, N, sea, D)
	local n = 0
	for i = 1, N do
		local h = dem[i]
		if h < sea then
			local d = (sea - h) / D
			local e = math.exp(2 * d)
			dem[i] = sea - D * (e - 1) / (e + 1)
			n = n + 1
		end
	end
	return n
end

-- Large rivers end in an estuary: the sea floods the lowest part of the
-- valley, widening towards the coast. Rivers with flow >= fmin (cells,
-- rain-weighted) get one; length and width grow with the log of the flow.
-- Only low ground is flooded, so cliffs and hills stay. Returns the count.
function P.estuaries(model, sea, fmin, o)
	o = o or {}
	local dem, lakes, dirs, flow = model.dem, model.lakes, model.dirs, model.rivers
	local X, Y = dem.X, dem.Y
	local N = X * Y
	local maxlen, maxw = o.maxlen or 30, o.maxw or 5
	local mouths = {}
	for i = 1, N do
		local h = dem[i]
		if h > sea and flow[i] >= fmin and lakes[i] <= h + 0.5 then
			local j = step(i, dirs[i], X)
			if j and j >= 1 and j <= N and dem[j] <= sea then mouths[#mouths + 1] = i end
		end
	end
	local count = 0
	for _, m in ipairs(mouths) do
		local F = flow[m]
		local g = log(F / fmin) / log(2) -- doublings above the threshold
		local len = min(maxlen, floor(5 + 4 * g))
		local W = min(maxw, 0.8 + 0.7 * g)
		-- the main stem, upstream from the mouth
		local path = {m}
		local c = m
		for _ = 1, len do
			local x = (c - 1) % X
			local best, bf = nil, 0
			local function up(k, d)
				if k >= 1 and k <= N and dirs[k] == d and flow[k] > bf then best, bf = k, flow[k] end
			end
			if x > 0 then up(c - 1, 2) end
			if x < X - 1 then up(c + 1, 4) end
			up(c - X, 1)
			up(c + X, 3)
			if not best or lakes[best] > dem[best] + 0.5 then break end
			c = best
			path[#path + 1] = c
		end
		local np = #path
		if np >= 3 then
			count = count + 1
			for k = 1, np do
				local f = 1 - (k - 1) / np -- 1 at the mouth
				local w = W * f ^ 1.3 + 0.35
				local depth = 1 + 3 * f
				local hmax = sea + 3 + 9 * f -- flood only low ground
				local ci = path[k]
				local cx, cy = (ci - 1) % X, floor((ci - 1) / X)
				local r = math.ceil(w)
				for dy = -r, r do
					local y = cy + dy
					if y >= 0 and y < Y then
						for dx = -r, r do
							local x = cx + dx
							if x >= 0 and x < X and dx * dx + dy * dy <= w * w then
								local q = y * X + x + 1
								if (q == ci or dem[q] < hmax) and dem[q] > sea - depth then
									dem[q] = sea - depth
								end
							end
						end
					end
				end
			end
		end
	end
	return count
end

-- Streams whose whole system reaches the sea with less than fmin flow are
-- removed (flow set to 0 upstream of the mouth): coasts get fewer, larger
-- rivers instead of a fringe of trickles. Returns the systems removed.
function P.coastal_creeks(model, sea, fmin)
	local dem, lakes, dirs, flow = model.dem, model.lakes, model.dirs, model.rivers
	local X = dem.X
	local N = X * dem.Y
	local removed = 0
	local queue = {}
	for i = 1, N do
		local h = dem[i]
		local f = flow[i]
		if h > sea and f > 0 and f < fmin and lakes[i] <= h + 0.5 then
			local j = step(i, dirs[i], X)
			if j and j >= 1 and j <= N and dem[j] <= sea then
				removed = removed + 1
				local nq, q = 1, 1
				queue[1] = i
				flow[i] = 0
				while q <= nq do
					local c = queue[q]; q = q + 1
					local x = (c - 1) % X
					local function up(k, d)
						if k >= 1 and k <= N and dirs[k] == d and flow[k] > 0 then
							flow[k] = 0
							nq = nq + 1
							queue[nq] = k
						end
					end
					if x > 0 then up(c - 1, 2) end
					if x < X - 1 then up(c + 1, 4) end
					up(c - X, 1)
					up(c + X, 3)
				end
			end
		end
	end
	return removed
end

-- Lakes in dry country: a lake keeps only as much water as its rivers
-- bring in. Each lake loses evap(i) (in the units of river flow: rain
-- per cell) from every cell of its surface; where its whole inflow is less
-- than that, it stops overflowing and shrinks to the size the inflow can
-- keep (a salt lake), or dries out completely. Its river downstream loses
-- that water. Lakes smaller than amin cells are left alone. Returns lakes
-- shrunk, lakes dried out.
function P.terminal_lakes(model, sea, evap, amin)
	local dem, lakes, dirs, rivers = model.dem, model.lakes, model.dirs, model.rivers
	local X, Y = dem.X, dem.Y
	local N = X * Y
	local seen = {}
	for i = 1, N do seen[i] = false end
	local queue, hs = {}, {}
	local nshrunk, ndry = 0, 0
	for i0 = 1, N do
		local L = lakes[i0]
		if not seen[i0] and L > dem[i0] + 0.5 then
			local nq = 1
			queue[1] = i0
			seen[i0] = true
			local q = 1
			while q <= nq do
				local j = queue[q]; q = q + 1
				local x = (j - 1) % X
				local k
				k = j - 1
				if x > 0 and not seen[k] and lakes[k] > dem[k] + 0.5 and abs(lakes[k] - L) < 1.5 then
					seen[k] = true; nq = nq + 1; queue[nq] = k
				end
				k = j + 1
				if x < X - 1 and not seen[k] and lakes[k] > dem[k] + 0.5 and abs(lakes[k] - L) < 1.5 then
					seen[k] = true; nq = nq + 1; queue[nq] = k
				end
				k = j - X
				if j > X and not seen[k] and lakes[k] > dem[k] + 0.5 and abs(lakes[k] - L) < 1.5 then
					seen[k] = true; nq = nq + 1; queue[nq] = k
				end
				k = j + X
				if j <= N - X and not seen[k] and lakes[k] > dem[k] + 0.5 and abs(lakes[k] - L) < 1.5 then
					seen[k] = true; nq = nq + 1; queue[nq] = k
				end
			end
			if nq >= amin then
				-- inflow: the flow at the outlet (the lake cell with the most);
				-- loss: evaporation over the surface
				local inflow, out, loss = 0, queue[1], 0
				for k = 1, nq do
					local c = queue[k]
					if rivers[c] > inflow then inflow, out = rivers[c], c end
					loss = loss + evap(c)
				end
				if inflow < loss then
					local mean_e = loss / nq
					local keep = floor(inflow / mean_e)
					for k = 1, nq do hs[k] = dem[queue[k]] end
					for k = nq + 1, #hs do hs[k] = nil end
					table.sort(hs)
					local level = keep >= 1 and hs[keep] + 0.6 or -1e9
					for k = 1, nq do
						local c = queue[k]
						if dem[c] < level then lakes[c] = level else lakes[c] = dem[c] end
					end
					if keep >= 1 then nshrunk = nshrunk + 1 else ndry = ndry + 1 end
					-- no outflow any more: the river below carries less
					local j, n = out, 0
					while j and n < 20000 do
						j = step(j, dirs[j], X)
						if not j then break end
						local r = rivers[j] - inflow
						rivers[j] = r > 0.05 and r or 0.05
						n = n + 1
						if dirs[j] == 0 then break end
					end
				end
			end
		end
	end
	return nshrunk, ndry
end

-- Ground below sea level that the open ocean does not reach (a closed
-- basin, dry or with its own lake). Marked with the bit 'flag' in geo, on
-- basins of at least amin cells and around them, so the mapgen does not
-- fill them with sea water. Smaller hollows are left to the sea. Returns
-- the cells marked.
function P.inland_basins(model, geo, sea, flag, amin)
	local dem, lakes = model.dem, model.lakes
	local X, Y = dem.X, dem.Y
	local N = X * Y
	local ocean, q = {}, {}
	for i = 1, N do ocean[i] = false end
	local qh = 0
	local function push(i)
		if not ocean[i] and dem[i] < sea and lakes[i] <= dem[i] + 0.5 then
			ocean[i] = true; qh = qh + 1; q[qh] = i
		end
	end
	for x = 0, X - 1 do push(x + 1); push((Y - 1) * X + x + 1) end
	for y = 0, Y - 1 do push(y * X + 1); push(y * X + X) end
	local qi = 1
	while qi <= qh do
		local i = q[qi]; qi = qi + 1
		local x = (i - 1) % X
		if x > 0 then push(i - 1) end
		if x < X - 1 then push(i + 1) end
		if i > X then push(i - X) end
		if i <= N - X then push(i + X) end
	end
	-- the basins: connected cells below sea level, not ocean
	local seen, mark = {}, {}
	for i = 1, N do seen[i] = false; mark[i] = false end
	local comp = {}
	for i0 = 1, N do
		if not seen[i0] and not ocean[i0] and dem[i0] < sea then
			local n = 1
			comp[1] = i0; seen[i0] = true
			local k = 1
			while k <= n do
				local j = comp[k]; k = k + 1
				local x = (j - 1) % X
				local function try(c)
					if not seen[c] and not ocean[c] and dem[c] < sea then
						seen[c] = true; n = n + 1; comp[n] = c
					end
				end
				if x > 0 then try(j - 1) end
				if x < X - 1 then try(j + 1) end
				if j > X then try(j - X) end
				if j <= N - X then try(j + X) end
			end
			if n >= amin then
				for c = 1, n do mark[comp[c]] = true end
			end
		end
	end
	-- and two cells around (never onto the ocean)
	local m2 = {}
	for _ = 1, 2 do
		for i = 1, N do m2[i] = mark[i] end
		for i = 1, N do
			if not m2[i] and not ocean[i] then
				local x = (i - 1) % X
				if (x > 0 and m2[i - 1]) or (x < X - 1 and m2[i + 1])
						or (i > X and m2[i - X]) or (i <= N - X and m2[i + X]) then
					mark[i] = true
				end
			end
		end
	end
	local nm = 0
	for i = 1, N do
		if mark[i] then geo[i] = bit.bor(geo[i], flag); nm = nm + 1 end
	end
	return nm
end

return P
