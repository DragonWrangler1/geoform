-- geoform_plates/tectonics.lua
--
-- Plate tectonics model for the pregeneration grid.
--
-- Produces, per grid cell:
--   base   : isostatic elevation of the crust (continents float high,
--            oceanic crust deepens with age = distance from its ridge)
--   static : relief that exists from the start (trenches, rifts, volcanoes)
--   active : relief raised by active plate boundaries over the simulation
--   old    : relief of ancient, inactive orogens (raised early, then left to
--            erode - old worn-down ranges inside continents)
--   geo    : geology flags (volcanic province, young volcano, rift, ...)
-- plus the plate list and a volcano list.
--
-- Plates: warped, weighted Voronoi regions. Each has a crust type, a
-- density and a rigid motion (translation + rotation about its centre,
-- a flat stand-in for an Euler pole). Boundaries are classified from the
-- relative velocity of the two plates projected on the boundary normal:
--   converging  continent-continent -> collision orogen + plateau
--               ocean-continent     -> trench, coastal range, volcanic arc
--               ocean-ocean         -> trench + volcanic island arc
--   diverging   oceanic             -> mid-ocean ridge (seafloor ages away)
--               continental         -> rift valley with raised shoulders
--   sliding                         -> transform fault valley
-- Hotspots stay fixed while plates move over them, leaving chains of
-- volcanoes that are older, more eroded and more sunken downstream.

local abs, floor, max, min, sqrt, exp, cos, sin, pi =
	math.abs, math.floor, math.max, math.min, math.sqrt, math.exp,
	math.cos, math.sin, math.pi

local M = {}
local bor = bit.bor
local history = dofile(core.get_modpath("geoform_plates") .. "/history.lua")

-- Geology flags (bit values in the 'geo' map)
M.GEO_VOLCANIC = 1   -- basaltic / volcanic province
M.GEO_CONE     = 2   -- on a young volcano: bare rock, no soil
M.GEO_RIFT     = 4
M.GEO_OROGEN   = 8

local ROLE_NONE, ROLE_COLLISION, ROLE_TRENCH, ROLE_ARC_CONT, ROLE_ARC_OCEAN,
	ROLE_RIDGE, ROLE_RIFT, ROLE_TRANSFORM = 0, 1, 2, 3, 4, 5, 6, 7
M.ROLE_NAMES = {[0] = "none", "collision", "trench", "continental arc",
	"island arc", "ridge", "rift", "transform"}

local function smoothstep(a, b, x)
	local t = (x - a) / (b - a)
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	return t * t * (3 - 2 * t)
end

local function gauss(x, w)
	local q = x / w
	return exp(-q * q)
end

-- Running-mean blur (edges clamped), separable, in place via tmp.
local BLUR_SUMS = {}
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
	-- (the vertical pass for all columns at once, walking rows in memory
	-- order: the same operations in the same order for each column)
	local S = BLUR_SUMS
	for x = 0, X - 1 do
		local s = 0
		for k = -r, r do s = s + tmp[min(max(k, 0), Y - 1) * X + x + 1] end
		S[x + 1] = s
	end
	for y = 0, Y - 1 do
		local row, add, sub = y * X, min(y + r + 1, Y - 1) * X, max(y - r, 0) * X
		for x = 1, X do
			local s = S[x]
			a[row + x] = s * inv
			S[x] = s + tmp[add + x] - tmp[sub + x]
		end
	end
end

local function noise_map(X, Y, seed, spread, octaves, persist)
	-- (octaves finer than a cell are left out: the grid cannot show them,
	-- and the engine refuses them)
	while octaves > 1 and spread / 2 ^ (octaves - 1) < 1 do octaves = octaves - 1 end
	local nm = ValueNoiseMap({
		offset = 0, scale = 1, seed = seed,
		spread = {x = spread, y = spread, z = spread},
		octaves = octaves, persistence = persist, lacunarity = 2,
		flags = "eased",
	}, {x = X, y = Y, z = 1})
	return nm:get_2d_map_flat({x = 0, y = 0})
end

-- Exact-ish Euclidean distance transform by vector propagation (two
-- chamfer passes). 'seed_of[i]' is true for source cells. Returns
-- dist[] and nearest[] (index of the nearest source cell).
-- (the visiting order and comparisons of the plain two-pass version, with
-- the neighbour test written out; dist and near may be tables to reuse,
-- the nearest-source coordinates are kept in scratch tables)
local NSX, NSY = {}, {}
local function distance_transform(X, Y, is_source, dist, near)
	local N = X * Y
	near, dist = near or {}, dist or {}
	local nsx, nsy = NSX, NSY
	local INF = 1e18
	for i = 1, N do
		if is_source[i] then
			near[i], dist[i] = i, 0
			local sx = (i - 1) % X
			nsx[i], nsy[i] = sx, (i - 1 - sx) / X
		else
			near[i], dist[i] = 0, INF
			nsx[i], nsy[i] = 0, 0
		end
	end
	for y = 0, Y - 1 do
		local row = y * X
		for x = 0, X - 1 do
			local i = row + x + 1
			local di = dist[i]
			if y > 0 then
				local j = i - X
				local s = near[j]
				if s ~= 0 then
					local dx, dy = x - nsx[j], y - nsy[j]
					local d = dx * dx + dy * dy
					if d < di then di = d; dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
				end
				if x > 0 then
					j = i - X - 1; s = near[j]
					if s ~= 0 then
						local dx, dy = x - nsx[j], y - nsy[j]
						local d = dx * dx + dy * dy
						if d < di then di = d; dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
					end
				end
				if x < X - 1 then
					j = i - X + 1; s = near[j]
					if s ~= 0 then
						local dx, dy = x - nsx[j], y - nsy[j]
						local d = dx * dx + dy * dy
						if d < di then di = d; dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
					end
				end
			end
			if x > 0 then
				local j = i - 1; local s = near[j]
				if s ~= 0 then
					local dx, dy = x - nsx[j], y - nsy[j]
					local d = dx * dx + dy * dy
					if d < di then dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
				end
			end
		end
		for x = X - 2, 0, -1 do
			local i = row + x + 1
			local j = i + 1; local s = near[j]
			if s ~= 0 then
				local dx, dy = x - nsx[j], y - nsy[j]
				local d = dx * dx + dy * dy
				if d < dist[i] then dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
			end
		end
	end
	for y = Y - 1, 0, -1 do
		local row = y * X
		for x = X - 1, 0, -1 do
			local i = row + x + 1
			local di = dist[i]
			if y < Y - 1 then
				local j = i + X
				local s = near[j]
				if s ~= 0 then
					local dx, dy = x - nsx[j], y - nsy[j]
					local d = dx * dx + dy * dy
					if d < di then di = d; dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
				end
				if x > 0 then
					j = i + X - 1; s = near[j]
					if s ~= 0 then
						local dx, dy = x - nsx[j], y - nsy[j]
						local d = dx * dx + dy * dy
						if d < di then di = d; dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
					end
				end
				if x < X - 1 then
					j = i + X + 1; s = near[j]
					if s ~= 0 then
						local dx, dy = x - nsx[j], y - nsy[j]
						local d = dx * dx + dy * dy
						if d < di then di = d; dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
					end
				end
			end
			if x < X - 1 then
				local j = i + 1; local s = near[j]
				if s ~= 0 then
					local dx, dy = x - nsx[j], y - nsy[j]
					local d = dx * dx + dy * dy
					if d < di then dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
				end
			end
		end
		for x = 1, X - 1 do
			local i = row + x + 1
			local j = i - 1; local s = near[j]
			if s ~= 0 then
				local dx, dy = x - nsx[j], y - nsy[j]
				local d = dx * dx + dy * dy
				if d < dist[i] then dist[i], near[i], nsx[i], nsy[i] = d, s, nsx[j], nsy[j] end
			end
		end
	end
	for i = 1, N do
		local d = dist[i]
		dist[i] = d < INF and sqrt(d) or 1e9
	end
	return dist, near
end

-- (for tools and tests)
M.helpers = {noise_map = noise_map, box_blur = box_blur,
	distance_transform = distance_transform, smoothstep = smoothstep}

--[[ params:
  seed, X, Y, cell (nodes per grid cell), vscale,
  nplates, continental (fraction of plates), hotspots
]]
function M.generate(p)
	local X, Y = p.X, p.Y
	local N = X * Y
	local rng = PcgRandom(p.seed)
	local function rand() return rng:next(0, 1000000) / 1000000 end
	-- Grid cells are p.cell nodes wide; feature widths below are in nodes
	-- and converted, so features keep their real size if blocksize changes.
	local C = 1 / p.cell
	local VS = p.vscale or 1
	-- Mountain height multiplier (land relief only; sea depths unchanged).
	local RS = (p.relief_scale or 0.5) * VS
	-- Stratovolcanoes shrink less than ranges so they stay steep cones.
	local VH = min(1, (p.relief_scale or 0.5) * 1.8) * VS
	local log = p.log or function() end

	------------------------------------------------------------------------
	-- Plates
	------------------------------------------------------------------------
	local NP = p.nplates
	local plates = {}
	local ncont = 0
	for k = 1, NP do
		local margin = 0.06
		local pl = {
			x = (margin + (1 - 2 * margin) * rand()) * X,
			y = (margin + (1 - 2 * margin) * rand()) * Y,
			w = 0.7 + 0.6 * rand(),     -- Voronoi weight: plate size variety
			density = rand(),           -- which oceanic plate sinks
		}
		pl.continental = rand() < p.continental
		if pl.continental then ncont = ncont + 1 end
		local a = rand() * 2 * pi
		local speed = 0.4 + 0.8 * rand()
		pl.vx, pl.vy = cos(a) * speed, sin(a) * speed
		pl.omega = (rand() - 0.5) * 2.4 / max(X, Y) -- rotation (rad per unit time)
		plates[k] = pl
	end

	------------------------------------------------------------------------
	-- Plate history (layout "history"): continents drifting, colliding and
	-- rifting from the start of time to the world's plate time
	-- (history.lua).
	------------------------------------------------------------------------
	local SC, HIST
	if p.layout == "history" then
		HIST = history.run(p, {X = X, Y = Y, noise_map = noise_map, box_blur = box_blur,
			distance_transform = distance_transform, smoothstep = smoothstep, log = log})
		SC = HIST.SC
	end
	-- Supercontinent layout: one large landmass (a warped, lobed blob sized
	-- from the continental fraction) and a few small continental islands
	-- out in the ocean. SC > 0 on land-to-be. Plates whose centre lies on
	-- it are continental, so collisions raise ranges inside and along it.
	if p.layout ~= "scattered" and p.layout ~= "history" then
		log("continents")
		SC = {}
		local r2 = PcgRandom(p.seed + 9191)
		local function rnd() return r2:next(0, 1000000) / 1000000 end
		-- How many continents: from the seed (1 to 4, one or two most
		-- often), unless the setting fixes it. Their sizes share the land.
		local NC = p.continents or 0
		if p.layout == "supercontinent" then NC = 1 end
		if NC < 1 then
			local r = rnd()
			NC = r < 0.35 and 1 or r < 0.65 and 2 or r < 0.87 and 3 or 4
		end
		local area = p.continental * 0.64 -- share of the map, all continents
		local wsum, ws = 0, {}
		for k = 1, NC do ws[k] = 0.5 + rnd(); wsum = wsum + ws[k] end
		table.sort(ws, function(u, v) return u > v end)
		local conts = {}
		for k = 1, NC do
			local R = math.sqrt(area * ws[k] / wsum / pi) * math.sqrt(X * Y)
			-- spread them out: keep the best of a few tries
			local bx, by, bs = X / 2, Y / 2, -1e30
			for _ = 1, (k == 1 and 1 or 80) do
				local m = min(0.45, 0.12 + R / X)
				local cx = k == 1 and NC == 1 and (0.38 + 0.24 * rnd()) * X
					or (m + (1 - 2 * m) * rnd()) * X
				local cy = k == 1 and NC == 1 and (0.38 + 0.24 * rnd()) * Y
					or (m + (1 - 2 * m) * rnd()) * Y
				local sc = 1e30
				for _, c in ipairs(conts) do
					local d = math.sqrt((cx - c[1]) ^ 2 + (cy - c[2]) ^ 2) - (R + c[3])
					if d < sc then sc = d end
				end
				if sc > bs then bx, by, bs = cx, cy, sc end
			end
			conts[k] = {bx, by, R}
		end
		local wsx = noise_map(X, Y, p.seed + 31, 0.35 * X, 3, 0.5)
		local wsy = noise_map(X, Y, p.seed + 32, 0.35 * X, 3, 0.5)
		local lob = noise_map(X, Y, p.seed + 33, 0.18 * X, 4, 0.5)
		for y = 0, Y - 1 do
			for x = 0, X - 1 do
				local i = y * X + x + 1
				local v, v2 = -1e30, -1e30
				for k = 1, NC do
					local c = conts[k]
					local R = c[3]
					local WA = 0.22 * R
					local dx, dy = x + wsx[i] * WA - c[1], y + wsy[i] * WA - c[2]
					local e = 1 - math.sqrt(dx * dx + dy * dy) / R
					if e > v then v, v2 = e, v elseif e > v2 then v2 = e end
				end
				-- a sea strait where two continents would meet, so they
				-- stay apart (it follows the line where they are equal)
				local cut = 0
				if v2 > -0.6 then
					cut = 1.4 * (1 - smoothstep(0, 0.22, v - v2)) * smoothstep(-0.6, -0.2, v2)
				end
				SC[i] = v + 0.45 * lob[i] - cut
			end
		end
		-- islands: small continental fragments in open ocean
		local isl = {}
		local nis = math.floor((p.islands or 1) * 9 + 0.5)
		for _ = 1, nis do
			for _ = 1, 60 do
				local ix, iy = math.floor((0.08 + 0.84 * rnd()) * X), math.floor((0.08 + 0.84 * rnd()) * Y)
				if SC[iy * X + ix + 1] < -0.5 then
					isl[#isl + 1] = {ix, iy, (0.012 + 0.035 * rnd()) * X}
					break
				end
			end
		end
		for _, t in ipairs(isl) do
			local ix, iy, ri = t[1], t[2], t[3]
			local e = math.ceil(ri * 1.8)
			for y = max(0, iy - e), min(Y - 1, iy + e) do
				for x = max(0, ix - e), min(X - 1, ix + e) do
					local i = y * X + x + 1
					local dx, dy = x + wsx[i] * ri * 0.5 - ix, y + wsy[i] * ri * 0.5 - iy
					local v = 1 - math.sqrt(dx * dx + dy * dy) / ri + 0.4 * lob[i]
					if v > SC[i] then SC[i] = v end
				end
			end
		end
		local rs = {}
		for k = 1, NC do rs[k] = math.floor(conts[k][3]) end
		log(("%d continent(s), radius %s cells, %d islands"):format(NC, table.concat(rs, "/"), #isl))
		ncont = 0
		for k = 1, NP do
			local pl = plates[k]
			local i = math.floor(pl.y) * X + math.floor(pl.x) + 1
			pl.continental = SC[i] > 0
			if pl.continental then ncont = ncont + 1 end
		end
	end
	-- At least two continental plates, so there are collisions and coasts.
	for k = 1, NP do
		if ncont >= 2 then break end
		if not plates[k].continental then plates[k].continental = true; ncont = ncont + 1 end
	end

	local function vel(pl, x, y)
		return pl.vx - pl.omega * (y - pl.y), pl.vy + pl.omega * (x - pl.x)
	end

	log("plates")
	local wpx = noise_map(X, Y, p.seed + 11, 3000 * C, 4, 0.55)
	local wpy = noise_map(X, Y, p.seed + 12, 3000 * C, 4, 0.55)
	local WARPAMP = 1800 * C
	local plate = {}
	if not HIST then
	for y = 0, Y - 1 do
		for x = 0, X - 1 do
			local i = y * X + x + 1
			local px, py = x + wpx[i] * WARPAMP, y + wpy[i] * WARPAMP
			local best, bd = 1, 1e30
			for k = 1, NP do
				local pl = plates[k]
				local dx, dy = px - pl.x, py - pl.y
				local d = (dx * dx + dy * dy) / (pl.w * pl.w)
				if d < bd then bd, best = d, k end
			end
			plate[i] = best
		end
	end
	else
		-- Plates now: one per piece of the supercontinent (its land plus
		-- the new ocean floor on its side of the ridge), and a few plates
		-- of old outer ocean that close in on the supercontinent.
		local FR, frags, nf = HIST.FR, HIST.frags, HIST.nf
		local r3 = PcgRandom(p.seed + 9393)
		local function rnd() return r3:next(0, 1000000) / 1000000 end
		plates = {}
		for k = 1, nf do
			local f = frags[k]
			plates[k] = {x = f.x, y = f.y, w = 1, density = rnd(),
				continental = true, vx = f.vx, vy = f.vy, omega = 0, piece = k}
		end
		local nout = min(max(floor(NP / 3), 4), 14)
		for _ = 1, nout do
			local px, py
			for _ = 1, 80 do
				px, py = (0.04 + 0.92 * rnd()) * X, (0.04 + 0.92 * rnd()) * Y
				if SC[floor(py) * X + floor(px) + 1] < -0.3 then break end
			end
			local ix, iy = HIST.cx - px, HIST.cy - py
			local il = sqrt(ix * ix + iy * iy)
			ix, iy = ix / max(il, 1), iy / max(il, 1)
			local sp, tang = 0.5 + 0.5 * rnd(), (rnd() - 0.5) * 0.8
			plates[#plates + 1] = {x = px, y = py, w = 0.7 + 0.6 * rnd(), density = rnd(),
				continental = false, vx = ix * sp - iy * tang, vy = iy * sp + ix * tang,
				omega = (rnd() - 0.5) * 1.2 / max(X, Y)}
		end
		NP = #plates
		ncont = nf
		-- distance to each piece's land
		local dk = {}
		for k = 1, nf do
			local src = {}
			for i = 1, N do src[i] = FR[i] == k and SC[i] > 0 end
			dk[k] = distance_transform(X, Y, src)
		end
		-- gap between two pieces: the narrowest ocean between their coasts
		local gap = {}
		for a = 1, nf do
			gap[a] = {}
			for b = 1, nf do gap[a][b] = 1e9 end
		end
		for i = 1, N do
			local a = FR[i]
			if a > 0 and SC[i] > 0 then
				for b = 1, nf do
					if b ~= a and dk[b][i] < gap[a][b] then gap[a][b] = dk[b][i] end
				end
			end
		end
		for y = 0, Y - 1 do
			for x = 0, X - 1 do
				local i = y * X + x + 1
				local pk
				if FR[i] > 0 and SC[i] > 0 then
					pk = FR[i]
				elseif HIST.NC > 1 and HIST.open > 0 then
					-- new ocean floor between two pieces goes with the nearer
					local a, b, da, db = 0, 0, 1e18, 1e18
					for k = 1, nf do
						local d = dk[k][i]
						if d < da then b, db, a, da = a, da, k, d elseif d < db then b, db = k, d end
					end
					if b > 0 and da + db <= gap[a][b] * 1.25 + 4 then pk = a end
				end
				if not pk then
					local px, py = x + wpx[i] * WARPAMP, y + wpy[i] * WARPAMP
					local bd = 1e30
					for k = nf + 1, NP do
						local pl = plates[k]
						local dx, dy = px - pl.x, py - pl.y
						local d = (dx * dx + dy * dy) / (pl.w * pl.w)
						if d < bd then bd, pk = d, k end
					end
				end
				plate[i] = pk
			end
		end
	end

	------------------------------------------------------------------------
	-- Crust: continental fraction, independent of plate outlines so that
	-- most coasts are passive margins inside plates, as on Earth.
	------------------------------------------------------------------------
	log("crust")
	-- Landforms are read where the ground is on its continent, so they move
	-- with it. After a rift they are slowly reworked into new ones (new
	-- basins, plains, hill country), so they do not stay the same forever.
	local function feature(sd, spread, oct, pers)
		if not HIST then return noise_map(X, Y, p.seed + sd, spread, oct, pers) end
		local nn = noise_map(X, Y, p.seed + sd + HIST.seed_new, spread, oct, pers)
		local FI, FIP, w = HIST.FI, HIST.FIP, HIST.rework
		local o = {}
		if w >= 1 then
			for i = 1, N do o[i] = nn[FI[i]] end
		else
			local no = noise_map(X, Y, p.seed + sd + HIST.seed_old, spread, oct, pers)
			for i = 1, N do o[i] = (1 - w) * no[FIP[i]] + w * nn[FI[i]] end
		end
		return o
	end
	local nc = feature(21, 2600 * C, 5, 0.55)
	local cont = {}
	local edge = 900 * C
	for y = 0, Y - 1 do
		for x = 0, X - 1 do
			local i = y * X + x + 1
			-- the map border is open ocean
			local e = min(x, y, X - 1 - x, Y - 1 - y)
			local ef = smoothstep(0, edge, e)
			if SC then
				local bias = plates[plate[i]].continental and 0.05 or -0.05
				cont[i] = smoothstep(-0.07, 0.07, 1.5 * SC[i] + 0.3 * nc[i] + bias - (1 - ef) * 1.2)
			else
				local bias = plates[plate[i]].continental and 0.42 or -0.6
				cont[i] = smoothstep(-0.07, 0.07, nc[i] + bias - (1 - ef) * 1.2)
			end
		end
	end

	------------------------------------------------------------------------
	-- Boundaries: classify each boundary cell from its own side.
	------------------------------------------------------------------------
	log("boundaries")
	local is_b, role, strength = {}, {}, {}
	local bnx, bny = {}, {}
	local R = 2
	local counts = {}
	for y = 0, Y - 1 do
		for x = 0, X - 1 do
			local i = y * X + x + 1
			local pa = plate[i]
			local other
			if x > 0 and plate[i - 1] ~= pa then other = plate[i - 1]
			elseif x < X - 1 and plate[i + 1] ~= pa then other = plate[i + 1]
			elseif y > 0 and plate[i - X] ~= pa then other = plate[i - X]
			elseif y < Y - 1 and plate[i + X] ~= pa then other = plate[i + X] end
			role[i], strength[i] = ROLE_NONE, 0
			if other then
				is_b[i] = true
				-- Normal: average offset towards the other plate's cells.
				local nx, ny = 0, 0
				for dy = -R, R do
					local yy = y + dy
					if yy >= 0 and yy < Y then
						for dx = -R, R do
							local xx = x + dx
							if xx >= 0 and xx < X and plate[yy * X + xx + 1] == other then
								nx, ny = nx + dx, ny + dy
							end
						end
					end
				end
				local nl = sqrt(nx * nx + ny * ny)
				if nl > 0 then nx, ny = nx / nl, ny / nl end
				bnx[i], bny[i] = nx, ny
				local A, B = plates[pa], plates[other]
				local ax, ay = vel(A, x, y)
				local bxv, byv = vel(B, x, y)
				local rx, ry = ax - bxv, ay - byv
				local conv = rx * nx + ry * ny          -- > 0: plates converge
				local shear = abs(rx * ny - ry * nx)
				-- crust on each side, a few cells away from the line
				local ox = min(max(floor(x + nx * 4 + 0.5), 0), X - 1)
				local oy = min(max(floor(y + ny * 4 + 0.5), 0), Y - 1)
				local ix = min(max(floor(x - nx * 4 + 0.5), 0), X - 1)
				local iy = min(max(floor(y - ny * 4 + 0.5), 0), Y - 1)
				local ca = cont[iy * X + ix + 1] > 0.5
				local cb = cont[oy * X + ox + 1] > 0.5
				local r, s = ROLE_NONE, 0
				if conv > 0.25 then
					s = conv
					if ca and cb then
						r = ROLE_COLLISION
					elseif ca then
						r = ROLE_ARC_CONT           -- the other side subducts under us
					elseif cb then
						r = ROLE_TRENCH             -- we subduct under a continent
					elseif A.density > B.density then
						r = ROLE_TRENCH             -- denser ocean plate sinks
					else
						r = ROLE_ARC_OCEAN
					end
				elseif conv < -0.25 then
					s = -conv
					r = (ca and cb) and ROLE_RIFT or ROLE_RIDGE
				elseif shear > 0.3 then
					s = shear
					r = ROLE_TRANSFORM
				end
				role[i], strength[i] = r, min(s, 1.6)
				counts[r] = (counts[r] or 0) + 1
			end
		end
	end
	local parts = {}
	for r = 0, 7 do
		if counts[r] then parts[#parts + 1] = M.ROLE_NAMES[r] .. "=" .. counts[r] end
	end
	log("boundary cells: " .. table.concat(parts, ", "))

	log("distance fields")
	local dist, near = distance_transform(X, Y, is_b)
	local is_ridge = {}
	for i = 1, N do is_ridge[i] = role[i] == ROLE_RIDGE end
	local rdist = distance_transform(X, Y, is_ridge)

	------------------------------------------------------------------------
	-- Elevation fields (nodes)
	------------------------------------------------------------------------
	log("relief")
	local base, static, active, old, geo = {}, {}, {}, {}, {}
	local nint = feature(31, 1500 * C, 4, 0.5)   -- interior relief
	local nsea = noise_map(X, Y, p.seed + 32, 600 * C, 3, 0.5)    -- abyssal hills
	local nold = feature(33, 5000 * C, 3, 0.5)   -- ancient sutures
	local nalong = noise_map(X, Y, p.seed + 34, 1200 * C, 2, 0.5) -- along-strike variation
	-- Intraplate ranges: crust far from any boundary still breaks up where
	-- stress is passed inland (fault-block ranges, basement uplifts such as
	-- the Rockies or Tian Shan). Ridged noise, masked to a few provinces.
	local nimask = feature(35, 4500 * C, 2, 0.5)
	local niridge = feature(36, 1300 * C, 4, 0.5)
	local nistrike = feature(37, 700 * C, 3, 0.5)
	local intra = {}
	local W = function(nodes) return nodes * C end
	-- Stable continental interiors: flat plains (sedimentary basins), and
	-- hill country worn down from mountains that eroded ages ago.
	local nplain = feature(38, 3500 * C, 2, 0.5)
	local nrelict = feature(39, 3000 * C, 2, 0.5)
	local nhill = feature(40, 650 * C, 3, 0.5)
	local nhill2 = feature(41, 260 * C, 2, 0.5)
	local plain, relict, relict_m = {}, {}, {}
	local PLAIN_LO, PLAIN_HI = 0.15 - p.plains, 0.45 - p.plains
	local RELICT_LO, RELICT_HI = 0.1 - p.relict_hills, 0.4 - p.relict_hills
	-- geology older than the breakup is read where the ground was on the
	-- supercontinent, so it carries on across the new oceans
	for i = 1, N do
		local c = cont[i]
		local oi = i
		-- Oceanic depth grows with crust age (distance from the ridge), the
		-- square-root law of a cooling lithosphere.
		local age = min(rdist[i] / W(4500), 1)
		local ocean = -(38 + 95 * sqrt(age)) + nsea[i] * 8
		local land = 28 + nint[oi] * 22
		base[i] = (ocean + (land - ocean) * c) * VS

		local s_static, s_active, g = 0, 0, 0
		local b = near[i]
		local d = dist[i]
		if b ~= 0 then
			local r, st = role[b], strength[b]
			-- Belts vary along strike: high massifs and lower stretches, so
			-- the tallest peaks come in groups, never alone.
			local along = 0.3 + 0.7 * smoothstep(-0.55, 0.55, nalong[i])
			if r == ROLE_COLLISION then
				s_active = (720 * gauss(d, W(700)) + 190 * (1 - smoothstep(W(600), W(1900), d)))
					* st * along
				g = M.GEO_OROGEN
			elseif r == ROLE_ARC_CONT then
				-- forearc dip, coastal range, volcanic arc behind it
				s_active = (500 * gauss(d - W(450), W(330)) + 100 * gauss(d - W(800), W(500)))
					* st * along
				s_static = -30 * gauss(d - W(120), W(90)) * st
				if d > W(450) and d < W(950) then g = M.GEO_VOLCANIC + M.GEO_OROGEN end
			elseif r == ROLE_ARC_OCEAN then
				s_active = 175 * gauss(d - W(300), W(150)) * st * along
				if d < W(500) then g = M.GEO_VOLCANIC end
			elseif r == ROLE_TRENCH then
				-- deep trench right at the line, slight outer rise beyond
				s_static = (-140 * gauss(d, W(100)) + 14 * gauss(d - W(360), W(150))) * st
			elseif r == ROLE_RIFT then
				s_static = (-95 * gauss(d, W(110)) + 55 * gauss(d - W(260), W(110))) * st
				if d < W(300) then g = M.GEO_RIFT + M.GEO_VOLCANIC end
			elseif r == ROLE_RIDGE then
				if d < W(150) then g = M.GEO_VOLCANIC end
			elseif r == ROLE_TRANSFORM then
				s_static = -22 * gauss(d, W(45)) * st
				s_active = 40 * gauss(d - W(120), W(90)) * st
			end
		end
		static[i] = s_static * VS
		active[i] = s_active * RS
		-- Ancient orogens: belts along noise zero-lines inside continents.
		local o = 1 - abs(nold[oi]) * 9
		old[i] = (o > 0 and o * o * 260 * c * c or 0) * RS
		geo[i] = g
		-- far from active boundaries, on continental crust
		local stable = c * smoothstep(W(250), W(800), d)
		local pm = smoothstep(PLAIN_LO, PLAIN_HI, nplain[oi]) * stable
		local rm = smoothstep(RELICT_LO, RELICT_HI, nrelict[oi]) * stable * (1 - pm)
		plain[i], relict_m[i] = pm, rm
		if rm > 0 then
			-- rounded hills in rough bands along an old grain
			local hh = 1 - abs(nhill[oi] + 0.4 * nhill2[oi])
			relict[i] = (hh * hh * 0.8 + 0.2 * (nhill2[oi] * 0.5 + 0.5)) * 120 * rm * RS
		else
			relict[i] = 0
		end
		old[i] = old[i] * (1 - pm)
		if HIST then
			-- Sutures where pieces collided at the last assembly: a great
			-- young range early in the cycle, an old worn belt later.
			local su = HIST.SUs[i] * c
			if su > 0 then
				-- young while the collision is recent, then worn into an
				-- old belt, then gone after a few cycles
				local sage = HIST.T - HIST.SUt[i]
				local young = 1 - smoothstep(0.3, 0.9, sage)
				local worn = smoothstep(0.3, 0.9, sage) * (1 - smoothstep(3, 6, sage))
				local CYC = (p.cycle or 0) > 0 and max(p.cycle, 0.5) or 0
				local takeover = false
				if CYC > 0 then
					-- With a plate cycle, a range raised while the oceans
					-- close keeps rising as long as the continents press
					-- together, up to the end of the cycle (the new
					-- supercontinent), and wears down through the next.
					local ct = HIST.SUt[i] / CYC
					local h = ct - floor(ct)
					if h >= 0.5 then
						local after = HIST.T - (floor(ct + 1e-9) + 1) * CYC
						-- (it takes over from the plate boundary range as the
						-- continents weld into one plate, at about that
						-- range's height, and keeps rising as the crust
						-- thickens, so the range never sags at the weld)
						local grow = 0.95 + 0.25 * smoothstep(0, 0.6, sage)
						takeover = true
						local s15 = su * sqrt(su)
						young = grow * (1 - smoothstep(0.2, 1.0, after)) * 1.6 * s15 / max(su * su, 1e-6)
						worn = smoothstep(0.2, 1.0, after) * (1 - smoothstep(4, 8, after)) * 1.7
					end
				end
				local along = 0.45 + 0.55 * smoothstep(-0.55, 0.55, nalong[i])
				if takeover then
					-- (the same range as the boundary's while the plates
					-- still meet: the higher of the two, never both)
					active[i] = max(active[i], 620 * su * su * young * along * RS)
				else
					active[i] = active[i] + 620 * su * su * young * along * RS
				end
				old[i] = old[i] + 230 * su * su * worn * (1 - pm) * RS
				if young > 0.3 and su > 0.5 and g == 0 then g = M.GEO_OROGEN; geo[i] = g end
			end
			-- Flood basalts along the new rift: a broad lava plateau that
			-- outlasts the eruptions, slowly wearing down as it drifts.
			if HIST.lip > 0 and c > 0.3 then
				local fl = (1 - smoothstep(W(300), W(1600), HIST.RE[i])) * HIST.lip
				if fl > 0 then
					static[i] = static[i] + 110 * fl * c * VS
					if fl > 0.4 and g == 0 then g = M.GEO_VOLCANIC; geo[i] = g end
				end
			end
		end
		local im = smoothstep(0.3, 0.55, nimask[oi]) * smoothstep(W(250), W(900), d) * (1 - pm)
		if im > 0 then
			local rr = 1 - abs(niridge[oi] + 0.35 * nistrike[oi])
			intra[i] = rr * rr * rr * 300 * im * c * RS
		else
			intra[i] = 0
		end
	end

	-- Seas trapped between colliding continents: the old sea floor stays
	-- low, a basin below sea level (like the Caspian or the Dead Sea
	-- depression), slowly filled with sediment as it ages. Whether it holds
	-- a lake, a salt lake or dry ground is decided later by the climate.
	if HIST and HIST.BA then
		local ba, tmp = {}, {}
		local anyb = false
		for i = 1, N do ba[i] = HIST.BA[i]; if ba[i] > 0 then anyb = true end end
		if anyb then
			for _ = 1, 2 do box_blur(ba, tmp, X, Y, max(1, floor(W(150) + 0.5))) end
			local nb = 0
			for i = 1, N do
				local b = min(ba[i] * 1.6, 1)
				if b > 0.01 then
					b = b * b * (3 - 2 * b)
					local bage = HIST.T - HIST.BT[i]
					-- (deep at first, filled to a low plain after a few cycles)
					local depth = (30 + 90 * (1 - smoothstep(0, 4, bage))) * VS
					local k = 1 - 0.85 * b
					active[i], intra[i], old[i], relict[i] = active[i] * k, intra[i] * k, old[i] * k, relict[i] * k
					static[i] = static[i] - b * (max(base[i] + static[i], 0) + depth * smoothstep(0.5, 1, b))
					if b > 0.5 then nb = nb + 1 end
				end
			end
			log(("trapped seas: %d cells of basin"):format(nb))
		end
	end

	------------------------------------------------------------------------
	-- Volcanoes: arcs along subduction zones, chains over hotspots
	------------------------------------------------------------------------
	log("volcanoes")
	local volcanoes = {}
	-- Active volcanoes are young: they are added after erosion (field
	-- 'young'). Extinct ones go into the reference and get worn down.
	local young = {}
	for i = 1, N do young[i] = 0 end
	local function add_cone(cx, cy, h, rad, active_v, shield)
		local field = active_v and young or static
		-- A cone rises only so far above the ground around it: tall
		-- volcanoes stand in high country, low ones on plains. Ocean
		-- volcanoes may still build islands.
		do
			local ci = min(max(floor(cy + 0.5), 0), Y - 1) * X + min(max(floor(cx + 0.5), 0), X - 1) + 1
			local g = base[ci] + static[ci] + active[ci] + intra[ci] + old[ci] + relict[ci]
			local hmax = 70 * VH + 0.7 * max(g, 0) + max(-g, 0)
			if h > hmax then h = hmax end
		end
		volcanoes[#volcanoes + 1] = {x = cx, y = cy, h = h, r = rad, active = active_v,
			shield = shield or nil}
		local r0 = rad * 1.6
		for y = max(0, floor(cy - r0)), min(Y - 1, floor(cy + r0) + 1) do
			for x = max(0, floor(cx - r0)), min(X - 1, floor(cx + r0) + 1) do
				local dx, dy = x - cx, y - cy
				local q = sqrt(dx * dx + dy * dy) / rad
				if q < 1.6 then
					local i = y * X + x + 1
					local f
					if shield then
						-- shield volcano: broad convex dome of fluid basalt
						f = q < 1 and (1 - q * q) ^ 1.3 * 0.9 + 0.1 * (1 - q / 1.6) or
							0.1 * (1 - q / 1.6)
					else
						-- stratovolcano: concave, steepening to the summit
						f = q < 1 and (1 - q) ^ 1.8 * 0.85 + 0.15 * (1 - q / 1.6) or
							0.15 * (1 - q / 1.6)
					end
					field[i] = field[i] + h * f
					geo[i] = bor(geo[i], M.GEO_VOLCANIC)
				end
			end
		end
	end

	local function hrand(i, k)
		local v = sin(i * 12.9898 + k * 78.233 + p.seed * 0.0001373) * 43758.5453
		return v - floor(v)
	end
	-- Arc volcanoes: pick well-spaced arc cells.
	local spacing = W(2200)
	local taken = {}
	local cellsz = max(1, floor(spacing))
	-- With a history: one draw per square of a lattice fixed on the plates
	-- (where the ground began), the volcano at the arc cell nearest a point
	-- drawn in the square, so the same volcanoes come at any resolution.
	local best = {}
	for i = 1, N do
		local b = near[i]
		if b ~= 0 and (role[b] == ROLE_ARC_CONT or role[b] == ROLE_ARC_OCEAN) then
			local want = role[b] == ROLE_ARC_CONT and W(680) or W(300)
			local d = dist[i]
			if abs(d - want) < 0.75 then
				local x = (i - 1) % X
				local y = (i - 1 - x) / X
				if HIST then
					-- picked by where the ground is on its plate, so the
					-- same volcanoes stay put as the world ages
					local o = HIST.OI[i]
					local ox = (o - 1) % X
					local oy = (o - 1 - ox) / X
					local kx, ky = floor(ox / spacing), floor(oy / spacing)
					local key = kx * 100003 + ky
					if hrand(key, 1) < 0.85 then
						local tx, ty = (kx + 0.15 + 0.7 * hrand(key, 5)) * spacing,
							(ky + 0.15 + 0.7 * hrand(key, 6)) * spacing
						local d2 = (ox - tx) ^ 2 + (oy - ty) ^ 2
						local c = best[key]
						if not c then c = {}; best[key] = c end
						if not c.d2 or d2 < c.d2 then c.d2, c.x, c.y, c.cont = d2, x, y, role[b] == ROLE_ARC_CONT end
					end
				else
					local key = floor(x / cellsz) * 100000 + floor(y / cellsz)
					if not taken[key] and rand() < 0.02 then
						taken[key] = true
						local h = (role[b] == ROLE_ARC_CONT and 260 or 190) * (0.6 + 0.5 * rand()) * VH
						add_cone(x, y, h, W(520 + 300 * rand()), rand() < 0.6)
					end
				end
			end
		end
	end

	do
		local keys = {}
		for key in pairs(best) do keys[#keys + 1] = key end
		table.sort(keys)
		for _, key in ipairs(keys) do
			local c = best[key]
			local h = (c.cont and 260 or 190) * (0.6 + 0.5 * hrand(key, 2)) * VH
			add_cone(c.x, c.y, h, W(520 + 300 * hrand(key, 3)), hrand(key, 4) < 0.6)
		end
	end

	-- Hotspot chains: the plate moves over a fixed plume; older volcanoes
	-- are carried away downstream, eroded and sunk.
	local nh = p.hotspots
	if HIST then
		-- fixed plumes; the chain grows as the plates move over them
		local r4 = PcgRandom(p.seed + 9595)
		rand = function() return r4:next(0, 1000000) / 1000000 end
	end
	for _ = 1, nh do
		local hx, hy = (0.1 + 0.8 * rand()) * X, (0.1 + 0.8 * rand()) * Y
		local hi = floor(hy) * X + floor(hx) + 1
		local pl = plates[plate[hi]]
		local vx, vy = vel(pl, hx, hy)
		local vl = sqrt(vx * vx + vy * vy)
		if vl > 0 then vx, vy = vx / vl, vy / vl end
		local n = 5 + floor(rand() * 4)
		local step = W(1300 + 600 * rand())
		if HIST then
			n = 1 + floor(HIST.age * (n - 0.01))
			step = step * 1.5
		end
		for k = 0, n - 1 do
			local cx, cy = hx + vx * step * k, hy + vy * step * k
			if cx > 2 and cy > 2 and cx < X - 3 and cy < Y - 3 then
				local age = k / n
				local h = (330 * (1 - age) ^ 1.3 + 40) * RS
				local rad = W(900 + 500 * (1 - age))
				if HIST then
					-- older ones are carried off, worn and sunk (guyots),
					-- so the chain is a line of islands, not a wall
					local kage = k / 8
					h = (330 * (1 - min(kage, 1)) ^ 1.8 + 15) * RS
					rad = W(650 + 450 * (1 - min(kage, 1)))
				end
				-- shield volcanoes: wide and low-angled
				add_cone(cx, cy, h, rad, k == 0, true)
			end
		end
	end
	log(("%d volcanoes"):format(#volcanoes))

	-- (the scratch tables are released: the world is made once)
	NSX, NSY, BLUR_SUMS = {}, {}, {}
	return {
		history = HIST and {age = HIST.T, pieces = HIST.NC} or nil,
		rework = HIST and {FI = HIST.FI, FIP = HIST.FIP, w = HIST.rework,
			seed_new = HIST.seed_new, seed_old = HIST.seed_old} or nil,
		plate = plate, plates = plates, cont = cont,
		base = base, static = static, young = young, intra = intra, active = active, old = old, geo = geo,
		plain = plain, relict = relict, relict_m = relict_m,
		volcanoes = volcanoes, role = role, dist = dist, near = near,
	}
end

return M
