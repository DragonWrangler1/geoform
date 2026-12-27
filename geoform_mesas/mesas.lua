-- geoform_mesas/mesas.lua: mesas and buttes in hot deserts. A slow mask
-- noise picks out patches of the desert, which rise as plateaus, with
-- buttes in front of them. Their height is then stepped by flat-lying
-- beds: hard caprock beds stand as cliffs with a bench on top, soft beds
-- between them weather back to steeper slopes, so the sides climb in
-- ledges and the tops are flat. The mapgen lays the same beds
-- (G.MESA_BEDS) in the rock of these columns (with geoform_geology), so
-- the bands show in the cliffs. Mesas only raise dry ground, stand back
-- from rivers, washes and lakes, and leave volcanoes alone. "Hot desert"
-- is the game's biome of desert stone: the columns must lie well inside
-- its share of the heat/humidity plane. Returns make(G), which builds the
-- two stream passes (base: the ground as first interpolated; relief: the
-- mesas) for one copy of the world grid.

local floor, min, max, sqrt = math.floor, math.min, math.max, math.sqrt
local band, bor = bit.band, bit.bor

local function smoothstep(a, b, x)
	local t = (x - a) / (b - a)
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	return t * t * (3 - 2 * t)
end

return function(G)
	local S, CONF = G.settings, G.conf
	local VS = G.vscale
	local rotated_noise = G.rotated_noise

	-- Bed sequence, bottom to top: {hard (caprock) or not, thickness}.
	G.MESA_BEDS = {{false, 4}, {true, 3}, {false, 6}, {true, 2}, {false, 3},
		{true, 5}, {false, 5}, {true, 2}, {false, 4}, {true, 3}}
	local MESA = {HEAT = {}, HUM = {}, W = {}, M = {}, T = {}, BU = {}, RISE = {}, SAT = {}, HS = {}, H0 = {}}
	-- how far a mesa raised each column (see grid.lua, G.MRISE)
	G.MRISE, G.MRISE_AREA = {}, MESA.RISE

	-- Height profile over one bed period: segments of {raw length, rise}.
	-- A hard bed rises over a short run, then stays level over a long one
	-- (its bench, so gently rising ground becomes broad flat steps); a soft
	-- bed rises over a little less than its thickness. Raw lengths are
	-- scaled so the period is as long in raw height as in nodes (the profile
	-- follows y = x on average, it only steps).
	function MESA.profile()
		local seg, raw, P = {}, 0, 0
		for _, b in ipairs(G.MESA_BEDS) do
			local hard, d = b[1], b[2]
			P = P + d
			if hard then
				seg[#seg + 1] = {0.1 * d, d}
				seg[#seg + 1] = {6 + d, 0}
				raw = raw + 0.1 * d + 6 + d
			else
				seg[#seg + 1] = {0.6 * d, d}
				raw = raw + 0.6 * d
			end
		end
		local k = P / raw
		for _, s in ipairs(seg) do s[1] = s[1] * k end
		MESA.SEG, MESA.P = seg, P
	end
	MESA.profile()

	-- Stepped height for a raw height.
	function MESA.step(r)
		local P = MESA.P
		local q = floor(r / P)
		local f = r - q * P
		local seg = MESA.SEG
		local out = q * P
		for i = 1, #seg do
			local s = seg[i]
			if f <= s[1] then
				return out + s[2] * f / s[1]
			end
			f = f - s[1]
			out = out + s[2]
		end
		return out
	end

	-- The game's surface biomes, for telling hot deserts apart: {heat,
	-- humidity, distance weight, desert or not}.
	function MESA.biomes()
		local list = MESA.list
		if list then return list end
		list = {}
		local al = core.registered_aliases or {}
		local dstone = al["mapgen_desert_stone"] or "default:desert_stone"
		local y = G.sea + 20
		local RB = core.ipc_get("geoform:biomes")
		for _, d in pairs(core.registered_biomes or {}) do
			local y0 = (d.min_pos and d.min_pos.y) or d.y_min or -31000
			local y1 = (d.max_pos and d.max_pos.y) or d.y_max or 31000
			local r = RB and RB[d.name]
			if r then y0, y1 = r.y_min, r.y_max; if r.off or r.mesa_only then y0 = y1 + 1 end end
			if y >= y0 and y <= y1 then
				local s = d.node_stone and (al[d.node_stone] or d.node_stone)
				local w = r and r.weight or d.weight or 1
				list[#list + 1] = {r and r.heat or d.heat_point or 50, r and r.humidity or d.humidity_point or 50,
					1 / (w > 0 and w or 1), s == dstone}
			end
		end
		MESA.list = list
		return list
	end

	-- How far (heat/humidity units) a climate lies inside the desert share of
	-- the plane; 0 outside it.
	function MESA.inside(heat, hum, list)
		local dd, best = 1e30, nil
		for i = 1, #list do
			local b = list[i]
			if b[4] then
				local dh, dm = heat - b[1], hum - b[2]
				local d = (dh * dh + dm * dm) * b[3]
				if d < dd then dd, best = d, b end
			end
		end
		if not best then return 0 end
		local m = 1e30
		for i = 1, #list do
			local b = list[i]
			if not b[4] then
				local dh, dm = heat - b[1], hum - b[2]
				local d = (dh * dh + dm * dm) * b[3]
				if d <= dd then return 0 end
				-- (distance to the bisector, for equal weights)
				local sh, sm = b[1] - best[1], b[2] - best[2]
				local g = (d - dd) / (2 * sqrt(sh * sh + sm * sm) + 1e-6)
				if g < m then m = g end
			end
		end
		return m
	end

	local MESA_AMP = 46 * VS -- plateau height above the surrounding flats

	function MESA.shape(ex0, ez0, nx, nz, H, WS, RD, GEO, sea, INL)
		if not G.has_climate() then return end
		local list = MESA.biomes()
		local any = false
		for i = 1, #list do if list[i][4] then any = true end end
		if not any then return end
		local n = nx * nz
		local HEAT, HUM, W = MESA.HEAT, MESA.HUM, MESA.W
		G.climate(ex0, ez0, nx, nz, HEAT, HUM)
		-- biome heat lost per node of height, as the mapgen has it
		local chill = MESA.chill
		if not chill then
			chill = (S.alpine_snow and (tonumber(CONF.get("alpine_chill")) or 0.24)
				or (tonumber(CONF.get("altitude_chill")) or 0.06)) / VS
			MESA.chill = chill
		end
		-- desert weight per column: fades in from 3 to 10 units inside
		local wmax = 0
		for j = 1, n do
			local h = H[j]
			local heat = HEAT[j]
			if h > sea + 20 then
				heat = heat - (h - sea - 20) * chill
			elseif h < sea and INL[j] then
				heat = heat + (sea - h) * chill
			end
			local w = smoothstep(3, 10, MESA.inside(heat, HUM[j], list))
			W[j] = w
			if w > wmax then wmax = w end
		end
		if wmax == 0 then return end
		local np = MESA.np
		if not np then
			local so = G.seed_offset
			np = {
				{offset = 0, scale = 1, seed = so + 7201, spread = {x = 170, y = 170, z = 170},
					octaves = 3, persistence = 0.5, lacunarity = 2, flags = "eased"},
				{offset = 0, scale = 1, seed = so + 7202, spread = {x = 40, y = 40, z = 40},
					octaves = 2, persistence = 0.5, lacunarity = 2, flags = "eased"},
				{offset = 0, scale = 1, seed = so + 7203, spread = {x = 22, y = 22, z = 22},
					octaves = 1, persistence = 0.5, lacunarity = 2, flags = "eased"},
			}
			MESA.np = np
		end
		local M, T, BU, RISE = MESA.M, MESA.T, MESA.BU, MESA.RISE
		rotated_noise(np[1], 0.83, ex0, ez0, nx, nz, M)
		rotated_noise(np[2], 1.71, ex0, ez0, nx, nz, T)
		rotated_noise(np[3], 2.39, ex0, ez0, nx, nz, BU)
		-- (mesas stand back from the sea too, leaving a coastal plain)
		local CDW = G.water_distance(nx, nz, H, WS, sea)
		-- The ground smoothed over about 50 nodes (box mean, from a summed
		-- area table): mesa tops are level with it, plus their height, so each
		-- is flat instead of following every rise of the ground beneath. It is
		-- the ground as first interpolated (H0), which depends on the position
		-- alone: the later passes are only exact in the requested area, and
		-- the steps would turn a small difference in the margin into a seam.
		-- (Columns of the requested area are more than R inside the work
		-- area, so their mean never reaches past its edge.)
		local SAT, HS, H0 = MESA.SAT, MESA.HS, MESA.H0
		local R = 24
		local w1 = nx + 1
		for x = 0, nx do SAT[x + 1] = 0 end
		for z = 1, nz do
			local acc, r, rs = 0, (z - 1) * nx, z * w1
			SAT[rs + 1] = 0
			for x = 1, nx do
				acc = acc + H0[r + x]
				SAT[rs + x + 1] = SAT[rs - w1 + x + 1] + acc
			end
		end
		for z = 0, nz - 1 do
			local za, zb = max(z - R, 0), min(z + R + 1, nz)
			for x = 0, nx - 1 do
				local j = z * nx + x + 1
				if W[j] > 0 then
					local xa, xb = max(x - R, 0), min(x + R + 1, nx)
					local sum = SAT[zb * w1 + xb + 1] - SAT[za * w1 + xb + 1]
						- SAT[zb * w1 + xa + 1] + SAT[za * w1 + xa + 1]
					HS[j] = sum / ((zb - za) * (xb - xa))
				end
			end
		end
		local cone = G.GEO_CONE
		for j = 1, n do
			local w = W[j]
			if w > 0 then
				local g = GEO[j]
				GEO[j] = bor(g, G.GEO_MESA)
				-- mask: large patches (mesas) with ragged edges from the finer
				-- noise, and buttes: small spots of the finest noise standing
				-- out in front of the mesas, where the mask is nearly high
				-- enough (the last remnants of a retreating cliff). Towards the
				-- desert's edge and towards water and washes it drops, so
				-- mesas get fewer there and their cliffs stand back behind a
				-- flat floor.
				local dw = min(CDW[j], RD[j])
				local mj = M[j]
				local m = mj + 0.12 * T[j]
					+ 0.4 * smoothstep(0.5, 0.75, BU[j]) * smoothstep(-0.3, 0.0, mj)
					- 0.3 * (1 - w) - 0.3 * (1 - smoothstep(4, 22, dw))
				-- profile across the edge: a talus slope at the foot, then a
				-- steep cliff up to the caprock
				local f = 0.4 * smoothstep(0.13, 0.2, m) + 0.6 * smoothstep(0.18, 0.21, m)
				local h = H[j]
				if f > 0 and dw >= 3 and band(g, cone) == 0 and floor(WS[j]) <= h then
					-- a higher tier in the middle of the larger mesas
					local a = MESA_AMP * (1 + 0.45 * smoothstep(0.5, 0.62, m))
					a = a * (0.6 + 0.4 * w)
					-- from the ground at the foot to the level top
					local r = floor(MESA.step(h + f * (HS[j] + a - h)) + 0.5)
					if r > h then H[j], RISE[j] = r, r - h end
				end
			end
		end
	end

	local H0 = MESA.H0
	return function(ctx)
		local H = ctx.H
		for j = 1, ctx.nx * ctx.nz do H0[j] = H[j] end
	end, function(ctx)
		local RISE = MESA.RISE
		for j = 1, ctx.nx * ctx.nz do RISE[j] = 0 end
		MESA.shape(ctx.x0, ctx.z0, ctx.nx, ctx.nz, ctx.H, ctx.WS, ctx.RD, ctx.GEO, ctx.sea, ctx.INL)
	end
end
