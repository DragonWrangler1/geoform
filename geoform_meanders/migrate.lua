-- geoform_meanders/migrate.lua
-- Meander migration of one river reach (a centre line in nodes), after
-- Howard and Knutson (1984): every point of the channel moves sideways, at
-- a rate set by the curvature there and, more strongly, by the curvature
-- upstream (weighted by an exponential decay), so bends grow and drift
-- downstream; where a loop's neck closes the loop is cut off and left as
-- an oxbow lake. Plain Lua, no engine calls.
--
-- migrate(line, o, st) -> line, oxbows, sinuosity, st
--   line: {x = {...}, z = {...}, u = {...}}: points from upstream to
--     downstream; u is the position along the original reach (0..1),
--     carried along so levels and widths can be read from it. The first
--     and last points stay fixed.
--   o: W (channel width, nodes); steps (this call's); rate; seed;
--     sinuosity (where it stops); free(x, z, u): whether the channel may
--     move to x, z (valley floor, away from other rivers); sweep(x, z, u)
--     (optional): called for the channel's points every few steps, for
--     the ground it sweeps over.
--   st: the state an earlier call returned for this reach, to go on from
--     there (its line, the cut-off loops, the step count; with smooth set,
--     the line is smoothed first); nil to start from line.
--   oxbows: list of {x = {...}, z = {...}, u = number} (the cut-off loops
--     clear of the channel; u where the cut was made).

local floor, max, min, abs, sqrt, sin, cos, exp =
	math.floor, math.max, math.min, math.abs, math.sqrt, math.sin, math.cos, math.exp

local OMEGA, GAMMA = -1, 2.5  -- local and upstream curvature weights

-- hash for the seeded start (no engine random numbers)
local function hrand(s, k)
	local v = sin(s * 12.9898 + k * 78.233) * 43758.5453
	return v - floor(v)
end

-- points every ds along the line (x, z and u interpolated); the ends
-- kept. Written into B (a spare line whose tables are reused), which is
-- returned; L's tables become the spare.
local function resample(L, ds, B)
	local x, z, u = L.x, L.z, L.u
	local n = #x
	B = B or {x = {}, z = {}, u = {}}
	local nx, nz, nu = B.x, B.z, B.u
	local old = #nx
	nx[1], nz[1], nu[1] = x[1], z[1], u[1]
	local m = 1
	local carry = 0 -- distance from the last point placed
	for i = 1, n - 1 do
		local x0, z0 = x[i], z[i]
		local dx, dz = x[i + 1] - x0, z[i + 1] - z0
		local l = sqrt(dx * dx + dz * dz)
		local t = ds - carry
		if t < l then
			local u0, du = u[i], u[i + 1] - u[i]
			while t < l do
				local f = t / l
				m = m + 1
				nx[m], nz[m] = x0 + dx * f, z0 + dz * f
				nu[m] = u0 + du * f
				t = t + ds
			end
		end
		carry = l - (t - ds)
	end
	-- the last point: replace the previous one if it is too close
	if not (carry < 0.4 * ds and m > 1) then m = m + 1 end
	nx[m], nz[m], nu[m] = x[n], z[n], u[n]
	for k = old, m + 1, -1 do nx[k], nz[k], nu[k] = nil, nil, nil end
	return B
end

-- Laplacian smoothing (the grid's corner-to-corner path has right angles)
local function smooth(L, passes, free)
	local x, z = L.x, L.z
	local n = #x
	for _ = 1, passes do
		for i = 2, n - 1 do
			local sx = 0.5 * x[i] + 0.25 * (x[i - 1] + x[i + 1])
			local sz = 0.5 * z[i] + 0.25 * (z[i - 1] + z[i + 1])
			if not free or free(sx, sz, L.u[i]) then x[i], z[i] = sx, sz end
		end
	end
end

local function length(L)
	local s = 0
	for i = 1, #L.x - 1 do
		local dx, dz = L.x[i + 1] - L.x[i], L.z[i + 1] - L.z[i]
		s = s + sqrt(dx * dx + dz * dz)
	end
	return s
end

-- neck cutoffs: two points far apart along the channel but closer than
-- 'gap' across; the loop between them is removed and returned
-- (H: work arrays kept between calls: a grid of cells over the line's
-- extent, each the head of a list of its points)
local function cutoffs(L, gap, minsep, oxbows, H)
	local x, z = L.x, L.z
	local n = #x
	local cs = gap
	local K, head, nxt = H.k, H.head, H.nxt
	local x0, z0, x1, z1 = x[1], z[1], x[1], z[1]
	for i = 2, n do
		local a, b = x[i], z[i]
		if a < x0 then x0 = a elseif a > x1 then x1 = a end
		if b < z0 then z0 = b elseif b > z1 then z1 = b end
	end
	-- (a border of one cell, so the neighbours of any cell are inside)
	local gx0, gz0 = floor(x0 / cs) - 1, floor(z0 / cs) - 1
	local gw = floor(x1 / cs) - gx0 + 2
	for i = 1, n do
		local k = (floor(z[i] / cs) - gz0) * gw + floor(x[i] / cs) - gx0
		K[i] = k
		nxt[i] = head[k] or 0
		head[k] = i
	end
	local g2 = gap * gap
	for i = 2, n - 1 do
		local k0 = K[i]
		local xi, zi = x[i], z[i]
		local lim = i + minsep
		local best
		for ddz = -gw, gw, gw do
			for ddx = -1, 1 do
				local j = head[k0 + ddz + ddx] or 0
				while j ~= 0 do
					if j > lim and j < n then
						local dx, dz = x[j] - xi, z[j] - zi
						if dx * dx + dz * dz < g2 and (not best or j > best) then best = j end
					end
					j = nxt[j]
				end
			end
		end
		if best then
			for q = 1, n do head[K[q]] = nil end
			local ox, oz = {}, {}
			for k = i, best do ox[#ox + 1], oz[#oz + 1] = x[k], z[k] end
			oxbows[#oxbows + 1] = {x = ox, z = oz, u = L.u[i]}
			local nx, nz, nu = {}, {}, {}
			for k = 1, i do nx[#nx + 1], nz[#nz + 1], nu[#nu + 1] = x[k], z[k], L.u[k] end
			for k = best, n do nx[#nx + 1], nz[#nz + 1], nu[#nu + 1] = x[k], z[k], L.u[k] end
			L.x, L.z, L.u = nx, nz, nu
			return true
		end
	end
	for q = 1, n do head[K[q]] = nil end
	return false
end

-- corner cutting (Chaikin): the grid's course turns at right angles from
-- cell corner to cell corner; three rounds give a smooth curve at the
-- scale of the cells. The ends are kept.
local function round_corners(L, rounds)
	for _ = 1, rounds do
		local x, z, u = L.x, L.z, L.u
		local n = #x
		local nx, nz, nu = {x[1]}, {z[1]}, {u[1]}
		for i = 1, n - 1 do
			local function put(f)
				nx[#nx + 1] = x[i] + (x[i + 1] - x[i]) * f
				nz[#nz + 1] = z[i] + (z[i + 1] - z[i]) * f
				nu[#nu + 1] = u[i] + (u[i + 1] - u[i]) * f
			end
			if i > 1 then put(0.25) end
			if i < n - 1 then put(0.75) end
		end
		nx[#nx + 1], nz[#nz + 1], nu[#nu + 1] = x[n], z[n], u[n]
		L.x, L.z, L.u = nx, nz, nu
	end
	return L
end

return function(line, o, st)
	local W = o.W
	local ds = max(2, 0.5 * W)
	local free = o.free
	local L
	if st then
		-- (the width may have changed since: the spacing follows it)
		L = resample(st.L, ds)
		-- (a course spliced from pieces: its joins smoothed)
		if st.smooth then
			smooth(L, 10, free)
			L = resample(L, ds)
			st.smooth = nil
		end
	else
		st = {it = 0, oxbows = {}}
		L = resample(round_corners({x = line.x, z = line.z, u = line.u}, 3), ds)
		smooth(L, 10, free)
		L = resample(L, ds)
		-- a seeded start: small sideways waves (about 6 to 14 widths long)
		do
			local n = #L.x
			local s = 0
			local ph = {}
			for k = 1, 3 do ph[k] = hrand(o.seed, k) * 6.2832 end
			local wl = {W * (9 + 5 * hrand(o.seed, 7)), W * (5 + 3 * hrand(o.seed, 8)), W * (17 + 6 * hrand(o.seed, 9))}
			local ox, oz = {}, {}
			for i = 1, n do
				local a = 0
				if i > 1 then
					local dx, dz = L.x[i] - L.x[i - 1], L.z[i] - L.z[i - 1]
					s = s + sqrt(dx * dx + dz * dz)
				end
				for k = 1, 3 do a = a + sin(s / wl[k] * 6.2832 + ph[k]) * (k == 1 and 0.25 or 0.12) end
				-- (tapered at the ends, which stay where they are)
				local tl = min(i - 1, n - i) * ds / (2 * W)
				a = a * W * min(1, tl)
				local i0, i1 = max(i - 1, 1), min(i + 1, n)
				local tx, tz = L.x[i1] - L.x[i0], L.z[i1] - L.z[i0]
				local tl2 = sqrt(tx * tx + tz * tz) + 1e-9
				ox[i], oz[i] = L.x[i] - tz / tl2 * a, L.z[i] + tx / tl2 * a
			end
			for i = 2, n - 1 do
				if not free or free(ox[i], oz[i], L.u[i]) then L.x[i], L.z[i] = ox[i], oz[i] end
			end
		end
		st.L0 = length(L)
	end
	-- bank erodibility: smooth value noise on a lattice of 6 widths,
	-- 0.35 to 1.65, fixed in place (so a reach is irregular, not a train of
	-- equal bends)
	local EL = 6 * W
	local latc = {}
	local function lat(ix, iz)
		local k = ix * 1000003 + iz
		local v = latc[k]
		if not v then v = hrand(o.seed + ix * 7.13 + iz * 131.7, 11); latc[k] = v end
		return v
	end
	local cix, ciz, l00, l10, l01, l11 -- (the lattice square used last)
	local function erod(px, pz)
		local gx, gz = px / EL, pz / EL
		local ix, iz = floor(gx), floor(gz)
		local fx, fz = gx - ix, gz - iz
		fx, fz = fx * fx * (3 - 2 * fx), fz * fz * (3 - 2 * fz)
		if ix ~= cix or iz ~= ciz then
			cix, ciz = ix, iz
			l00, l10, l01, l11 = lat(ix, iz), lat(ix + 1, iz), lat(ix, iz + 1), lat(ix + 1, iz + 1)
		end
		local a = l00 + (l10 - l00) * fx
		local b = l01 + (l11 - l01) * fx
		return 0.35 + 1.3 * (a + (b - a) * fz)
	end
	local oxbows = st.oxbows
	local decay = exp(-ds / (o.decay or 2.5) / W) -- upstream influence over ~2.5 widths
	local step = o.rate or 0.035 -- largest move per step, in widths
	-- (the step counts below are for a rate of 0.035)
	local per = 0.035 / step
	local DIST = max(1, floor(25 * per + 0.5))
	local STALL, STALL0 = max(4, floor(75 * per + 0.5)) * 4, floor(1200 * per + 0.5)
	local C, A, MX, MZ = {}, {}, {}, {}
	local spare -- (resample's spare line)
	local CH = {k = {}, head = {}, nxt = {}} -- (the cutoff grid)
	local L0 = st.L0
	local target = o.sinuosity or 1.8
	local lastlen = st.lastlen
	local sweep = o.sweep
	for _ = 1, st.done and 0 or o.steps do
		local it = st.it + 1
		st.it = it
		local x, z = L.x, L.z
		local n = #x
		if n < 5 then break end
		-- signed curvature times the width (dimensionless)
		C[1], C[n] = 0, 0
		for i = 2, n - 1 do
			local ax, az = x[i] - x[i - 1], z[i] - z[i - 1]
			local bx, bz = x[i + 1] - x[i], z[i + 1] - z[i]
			local la, lb = sqrt(ax * ax + az * az), sqrt(bx * bx + bz * bz)
			local cr = ax * bz - az * bx
			local dt = ax * bx + az * bz
			local ang = math.atan2(cr, dt)
			C[i] = ang / (0.5 * (la + lb) + 1e-9) * W
		end
		-- curvature upstream, decaying with distance
		local acc = 0
		for i = 1, n do
			acc = decay * acc + (1 - decay) * C[i]
			A[i] = acc
		end
		-- sideways move: towards the outer bank of the bends
		for i = 2, n - 1 do
			local R = OMEGA * C[i] + GAMMA * A[i]
			if R > 1 then R = 1 elseif R < -1 then R = -1 end
			local tx, tz = x[i + 1] - x[i - 1], z[i + 1] - z[i - 1]
			local tl = sqrt(tx * tx + tz * tz) + 1e-9
			-- (positive R: to the right of the flow; the banks erode
			-- unevenly, by a pattern fixed in place)
			local m = R * step * W * erod(x[i], z[i])
			local taper = min(1, min(i - 1, n - i) * ds / (3 * W))
			m = m * taper
			MX[i], MZ[i] = x[i] + tz / tl * m, z[i] - tx / tl * m
		end
		-- small disturbances (bank slumps, fallen trees) keep starting new
		-- bends, upstream as well
		if it % DIST == 0 then
			for i = 2, n - 1 do
				local q = (hrand(o.seed + it * 0.618, i * 1.7) - 0.5) * 0.04 * W
				local tx, tz = x[i + 1] - x[i - 1], z[i + 1] - z[i - 1]
				local tl = sqrt(tx * tx + tz * tz) + 1e-9
				MX[i], MZ[i] = MX[i] + tz / tl * q, MZ[i] - tx / tl * q
			end
		end
		for i = 2, n - 1 do
			if not free or free(MX[i], MZ[i], L.u[i]) then x[i], z[i] = MX[i], MZ[i] end
		end
		L, spare = resample(L, ds, spare), L
		if it % 4 == 0 then
			-- (the channel is W wide: the necks close when the centre lines
			-- come within about a width and a half)
			local cut = false
			while cutoffs(L, 1.5 * W, math.ceil(4 * W / ds), oxbows, CH) do cut = true end
			-- (a cut replaces L's tables: the old ones are no longer spare)
			if cut then spare = nil end
			L, spare = resample(L, ds, spare), L
			local len = length(L)
			if len >= target * L0 then st.done = true; break end
			-- (the valley or other rivers hold it: no longer growing)
			-- (the bends start slowly: only checked from step 1200)
			if it % STALL == 0 and it >= STALL0 then
				if lastlen and len < lastlen * 1.003 then st.done = true; break end
				lastlen = len
			end
		end
		if sweep and it % 8 == 0 then
			local px, pz, pu = L.x, L.z, L.u
			for i = 1, #px do sweep(px[i], pz[i], pu[i]) end
		end
	end
	st.L, st.lastlen = L, lastlen
	-- oxbows the channel later swept over are dropped where it runs: each
	-- is split into the pieces that stay clear of it (a width and a half)
	local hash, cs = {}, 2 * W
	for i = 1, #L.x do
		local k = floor(L.x[i] / cs) * 1000003 + floor(L.z[i] / cs)
		local b = hash[k]
		if not b then b = {}; hash[k] = b end
		b[#b + 1] = i
	end
	local function near(px, pz)
		local cx, cz = floor(px / cs), floor(pz / cs)
		for ddz = -1, 1 do
			for ddx = -1, 1 do
				local b = hash[(cx + ddx) * 1000003 + cz + ddz]
				if b then
					for _, j in ipairs(b) do
						local dx, dz = L.x[j] - px, L.z[j] - pz
						if dx * dx + dz * dz < (1.5 * W) ^ 2 then return true end
					end
				end
			end
		end
		return false
	end
	local kept = {}
	for _, ob in ipairs(oxbows) do
		local cur
		for i = 1, #ob.x do
			if near(ob.x[i], ob.z[i]) then
				cur = nil
			else
				if not cur then cur = {x = {}, z = {}, u = ob.u}; kept[#kept + 1] = cur end
				cur.x[#cur.x + 1], cur.z[#cur.z + 1] = ob.x[i], ob.z[i]
			end
		end
	end
	local out = {}
	for _, ob in ipairs(kept) do
		-- (a piece shorter than three widths is not worth a lake)
		if #ob.x * ds >= 3 * W then out[#out + 1] = ob end
	end
	return L, out, length(L) / L0, st
end
