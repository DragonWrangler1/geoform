-- geoform_glaciers/glaciers.lua: valley glaciers of the last ice age,
-- carved into the world grid at pregeneration.
-- Directions (rivermapper): 1 = i+X, 2 = i+1, 3 = i-X, 4 = i-1, 0 = none.

local floor, max, min, sqrt, abs = math.floor, math.max, math.min, math.sqrt, math.abs

local function step(i, d, X)
	if d == 1 then return i + X elseif d == 2 then return i + 1
	elseif d == 3 then return i - X elseif d == 4 then return i - 1 end
end

-- Valley glaciers (of the last ice age): ice builds up above the glacier
-- snowline (o.drop nodes below the present snowline), flows down the river
-- network and melts below it. Where it flows it carves the valley into a
-- U-shaped trough, deeper and wider for bigger glaciers; troughs that
-- reach the coast are cut below sea level and flood into fjords. A glacier
-- that ends on land leaves a terminal moraine ridge across its valley
-- (often damming a lake), marked with 'flag' in geo. heat: sea-level
-- biome heat. Returns the troughs' cell count, moraines.
local function glacial_valleys(model, geo, heat, sea, chill, VS, flag, o)
	o = o or {}
	local dem, dirs = model.dem, model.dirs
	local X, Y = dem.X, dem.Y
	local N = X * Y
	local drop = (o.drop or 120) * VS
	local tmin = o.min_ice or 200
	-- (ice in units of 30-node cells: area of a cell in those, and the
	-- trough width per such cell in cells)
	local A, cw = o.cell_area or 1, o.cell_width or 1
	local down, indeg, ice, ela, left = {}, {}, {}, {}, {}
	for i = 1, N do indeg[i] = 0 end
	for i = 1, N do
		local k = step(i, dirs[i], X)
		if not k or k < 1 or k > N then k = 0 end
		down[i] = k
		if k > 0 then indeg[k] = indeg[k] + 1 end
		ela[i] = sea + (heat[i] - 20) / chill - drop
		local h = dem[i]
		ice[i] = h > ela[i] and h > sea and (h - ela[i]) * A or 0
	end
	-- upstream to downstream: each cell passes on what survives melting
	local queue, qh, qt = {}, 1, 0
	for i = 1, N do
		if indeg[i] == 0 then qt = qt + 1; queue[qt] = i end
	end
	local order = {}
	while qh <= qt do
		local i = queue[qh]; qh = qh + 1
		order[#order + 1] = i
		local h = dem[i]
		local melt = h < ela[i] and (ela[i] - h) * 4 * A or 0
		if h <= sea then melt = 1e9 end -- (calves into the sea)
		local l = ice[i] - melt
		left[i] = l
		local k = down[i]
		if k > 0 then
			if l > 0 then ice[k] = ice[k] + l end
			local c = indeg[k] - 1
			indeg[k] = c
			if c == 0 then qt = qt + 1; queue[qt] = k end
		end
	end
	-- carve the troughs (heights as they were, so the order doesn't matter)
	local orig = {}
	for i = 1, N do orig[i] = dem[i] end
	local ntrough, nmoraine = 0, 0
	for _, i in ipairs(order) do
		local q = ice[i]
		if q > tmin then
			ntrough = ntrough + 1
			local sq = sqrt(q)
			local D = min(0.9 * sq, 70) * VS
			-- (ice sheets feed huge glaciers: the trough stays a valley)
			local Wc = min(1 + 0.05 * sq, 3.5) * cw
			local fl = orig[i] - D
			local cx, cy = (i - 1) % X, floor((i - 1) / X)
			local r = math.ceil(Wc)
			for dy = -r, r do
				local y = cy + dy
				if y >= 0 and y < Y then
					for dx = -r, r do
						local x = cx + dx
						if x >= 0 and x < X then
							local d = sqrt(dx * dx + dy * dy) / Wc
							if d <= 1 then
								local j = y * X + x + 1
								local t = fl + d * d * D
								if t < dem[j] then dem[j] = t end
							end
						end
					end
				end
			end
			-- the snout: the glacier melts away here, on land
			local k = down[i]
			if k > 0 and left[i] <= tmin and orig[k] > sea + 2 then
				nmoraine = nmoraine + 1
				local kx, ky = (k - 1) % X, floor((k - 1) / X)
				local d = dirs[i]
				local lx, ly = 1, 0 -- across the valley
				if d == 2 or d == 4 then lx, ly = 0, 1 end
				local rh = (4 + min(sq * 0.08, 8)) * VS
				-- downstream, along the flow
				local fx, fy = kx - cx, ky - cy
				for s2 = -r - 1, r + 1 do
					-- the ridge bows out downstream in the middle
					local fw = floor(1.5 * (1 - (s2 / (r + 1)) ^ 2) + 0.5)
					local x, y = kx + lx * s2 + fx * fw, ky + ly * s2 + fy * fw
					if x >= 0 and y >= 0 and x < X and y < Y then
						local j = y * X + x + 1
						if orig[j] > sea + 1 then
							local f = 1 - abs(s2) / (r + 2)
							dem[j] = max(dem[j], min(orig[k], orig[j]) + rh * f)
							geo[j] = bit.bor(geo[j], flag)
						end
					end
				end
			end
		end
	end
	return ntrough, nmoraine
end

return glacial_valleys
