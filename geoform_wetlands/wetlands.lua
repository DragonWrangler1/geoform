-- geoform_wetlands/wetlands.lua: deltas and the marsh map, built into the
-- world grid at pregeneration.
-- Directions (rivermapper): 1 = i+X, 2 = i+1, 3 = i-X, 4 = i-1, 0 = none.

local floor, max, min, exp, sqrt, log, abs = math.floor, math.max, math.min, math.exp, math.sqrt, math.log, math.abs

local function step(i, d, X)
	if d == 1 then return i + X elseif d == 2 then return i + 1
	elseif d == 3 then return i - X elseif d == 4 then return i - 1 end
end

-- Deltas: a share of the large rivers reaching the open sea have built a
-- fan of low land out from their mouth (the rest keep their estuary or
-- plain mouth). Inside the fan, shallow sea floor (less than 30 nodes
-- deep) is raised to just above sea level, sloping to a shallow fringe at
-- its edge, so the shelf shapes the delta; the river then finds its way
-- across it. Fan cells are marked in mark[], and the mouths (grid x, y)
-- listed in where[] if given. cell: nodes per grid cell. Returns the count.
local function deltas(model, sea, fmin, share, seed, mark, where, cell, estuaries)
	local dem, lakes, dirs, flow = model.dem, model.lakes, model.dirs, model.rivers
	local X, Y = dem.X, dem.Y
	local N = X * Y
	local function hash(i, k)
		local v = math.sin(i * 12.9898 + k * 78.233 + seed * 0.000137) * 43758.5453
		return v - floor(v)
	end
	-- the open ocean: at or below sea level and connected to the map edge
	-- (not lakes, nor basins below sea level)
	local ocean = {}
	do
		local q, qn, qi = {}, 0, 1
		local function seed_cell(j)
			if not ocean[j] and dem[j] <= sea then
				ocean[j] = true
				qn = qn + 1
				q[qn] = j
			end
		end
		for x = 1, X do seed_cell(x); seed_cell(N - X + x) end
		for y = 0, Y - 1 do seed_cell(y * X + 1); seed_cell(y * X + X) end
		while qi <= qn do
			local j = q[qi]
			qi = qi + 1
			local jx = (j - 1) % X
			if jx > 0 then seed_cell(j - 1) end
			if jx < X - 1 then seed_cell(j + 1) end
			if j > X then seed_cell(j - X) end
			if j <= N - X then seed_cell(j + X) end
		end
	end
	local mouths = {}
	-- rivers that ended in an estuary: the delta fills it back in (a river
	-- builds one or the other), from the original mouth
	local est_at = {}
	for _, e in ipairs(estuaries or {}) do
		local i = e.mouth
		if e.flow >= fmin and hash(i, 1) < share then
			local j = step(i, e.dir, X)
			if j and j >= 1 and j <= N and ocean[j] then
				mouths[#mouths + 1] = {i, j, e}
				est_at[i] = true
			end
		end
	end
	for i = 1, N do
		local h = dem[i]
		if h > sea and flow[i] >= fmin and lakes[i] <= h + 0.5 and hash(i, 1) < share and not est_at[i] then
			local j = step(i, dirs[i], X)
			if j and j >= 1 and j <= N and ocean[j] then mouths[#mouths + 1] = {i, j} end
		end
	end
	local count = 0
	for _, m in ipairs(mouths) do
		local i, j, est = m[1], m[2], m[3]
		local carved
		if est then
			-- fill the estuary back in for the test (put back if no delta)
			carved = {}
			for _, q in ipairs(est.cells) do
				carved[q] = dem[q]
				dem[q] = est.old[q]
			end
		end
		local ix, iy = (i - 1) % X, floor((i - 1) / X)
		local jx, jy = (j - 1) % X, floor((j - 1) / X)
		local ux, uy = jx - ix, jy - iy -- out to sea
		local g = log((est and est.flow or flow[i]) / fmin) / log(2)
		local R = min(420, 120 + 90 * g) / cell -- (in nodes, then cells)
		local min_shallow = math.max(1, 4 * (30 / cell) ^ 2) -- (4 cells of 30 nodes)
		local r = math.ceil(R)
		-- only into open sea with some shallow water: much of the fan area
		-- must be sea
		local nsea, nshallow, ncell = 0, 0, 0
		for dy = -r, r do
			for dx = -r, r do
				local x, y = ix + dx, iy + dy
				local d = sqrt(dx * dx + dy * dy)
				if x >= 0 and y >= 0 and x < X and y < Y and d > 0 and d <= R
						and (dx * ux + dy * uy) / d > 0.35 then
					local q = y * X + x + 1
					ncell = ncell + 1
					if ocean[q] and dem[q] <= sea then
						nsea = nsea + 1
						if dem[q] > sea - 25 then nshallow = nshallow + 1 end
					end
				end
			end
		end
		if not (nsea >= 0.4 * ncell and nshallow >= min_shallow) and carved then
			for q, v in pairs(carved) do dem[q] = v end
		end
		if nsea >= 0.4 * ncell and nshallow >= min_shallow then
			count = count + 1
			if where then where[#where + 1] = {ix, iy} end
			mark[i] = 1
			-- lobes: the fan's reach varies with the direction
			local l1, l2 = hash(i, 2) * 6.28, hash(i, 3) * 6.28
			for dy = -r, r do
				for dx = -r, r do
					local x, y = ix + dx, iy + dy
					local d = sqrt(dx * dx + dy * dy)
					if x >= 0 and y >= 0 and x < X and y < Y and d > 0 then
						local c = (dx * ux + dy * uy) / d
						local a = math.atan2(dy, dx)
						local reach = R * (0.55 + 0.45 * c) * (0.8 + 0.12 * math.sin(3 * a + l1)
							+ 0.08 * math.sin(5 * a + l2))
						if c > 0.2 and d <= reach then
							local q = y * X + x + 1
							-- (the fan builds out over shallow open sea, and
							-- the low coast beside it)
							if dem[q] > sea - 30 and (ocean[q] or (dem[q] > sea and dem[q] <= sea + 1)) then
								local f = d / reach
								local want = sea + 2.2 - 3.4 * f * f
								if want > dem[q] then dem[q] = want end
								mark[q] = 1
							end
						end
					end
				end
			end
		end
	end
	return count
end

-- Wetness 0..1 per cell, where marshes form: river floodplains (low flat
-- ground beside large rivers, up to 4 cells out and a few nodes above the
-- river), low coastal flats and delta fans. Scaled down in dry climates.
-- hum: biome humidity per cell (0..100). Returns the array.
local function wetlands(model, sea, fbig, hum, mark, VS, cell)
	local dem, lakes, flow = model.dem, model.lakes, model.rivers
	local X, Y = dem.X, dem.Y
	local N = X * Y
	local wet, lvl, dist = {}, {}, {}
	-- (marshes reach 120 nodes from the big rivers, 4 cells of 30 nodes)
	local reach = 120 / (cell or 30)
	local queue, nq = {}, 0
	for i = 1, N do
		wet[i] = 0
		dist[i] = 1e9
		if dem[i] > sea and flow[i] >= fbig and lakes[i] <= dem[i] + 0.5 then
			dist[i], lvl[i] = 0, dem[i]
			nq = nq + 1
			queue[nq] = i
		end
	end
	-- breadth-first out from the big rivers, carrying the river's level
	local q = 1
	while q <= nq do
		local c = queue[q]; q = q + 1
		local d = dist[c] + 1
		if d <= reach then
			local x = (c - 1) % X
			local function visit(k)
				if dist[k] > d then
					dist[k], lvl[k] = d, lvl[c]
					nq = nq + 1
					queue[nq] = k
				end
			end
			if x > 0 then visit(c - 1) end
			if x < X - 1 then visit(c + 1) end
			if c > X then visit(c - X) end
			if c <= N - X then visit(c + X) end
		end
	end
	for i = 1, N do
		local h = dem[i]
		local w = 0
		if mark[i] then
			w = 1
		end
		if h > sea and lakes[i] <= h + 0.5 then
			if dist[i] <= reach and h - lvl[i] <= 3 * VS then
				w = 0.9 * (1 - dist[i] / (reach * 1.25))
			end
			if h <= sea + 3 * VS then w = max(w, 0.5) end
		end
		if w > 0 then
			local t = (hum[i] - 38) / 22
			if t < 0 then t = 0 elseif t > 1 then t = 1 end
			w = w * t * t * (3 - 2 * t)
		end
		wet[i] = w
	end
	return wet
end

return {deltas = deltas, wetlands = wetlands}
