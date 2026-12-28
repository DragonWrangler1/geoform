-- geoform_plates/history.lua
-- Plate history for the "history" layout: a simulation of continents
-- drifting, colliding and rifting, run from the start of time up to the
-- plate time of the world (its seed / 1000).
--
-- At time 0 all land is one supercontinent, which rifts at once into a few
-- pieces. From then on every piece of continent moves on its own:
--  * it keeps its momentum, its path slowly curving (plates turn about
--    their poles of rotation), at a typical plate speed;
--  * near the map edge it is turned back (the edge stands in for the far
--    side of the globe);
--  * when two pieces meet they collide: they keep pressing into each other
--    for a while (the crust between them folds up into a great range),
--    then move on as one, welded along a suture;
--  * a continent that has gathered most of the land (a supercontinent),
--    or any big one left alone for long enough, rifts again, along new
--    lines, and its pieces drift apart.
-- Nothing pulls the continents together: they meet because they move.
--
-- With a plate cycle (p.cycle, in units of time; 2 = 2000 seeds) the
-- history follows a Wilson cycle instead:
--  * at the start of each cycle the supercontinent rifts;
--  * for the first half its pieces spread out, mostly towards the poles,
--    and the big ones rift again into subcontinents (which may already
--    run into others); halfway (1000 seeds) they are furthest apart;
--  * in the second half the oceans close: every continent turns towards
--    a common meeting point, they collide and weld, and at the end of the
--    cycle the land is one supercontinent again, which then rifts anew.
--
-- Each rift starts a new "epoch": the land as it is then is drawn into a
-- new base map, and its pieces are cut out of it. Between rifts the pieces
-- move rigidly (on a coarse grid, for collisions). The world at the end is
-- drawn from the pieces at full resolution.
--
-- Continents also change between collisions: after each rift the coasts
-- are slowly reshaped (shelves flooded or exposed) and the interior
-- landforms reworked (new basins, plains and hill country), so the same
-- shapes do not come back cycle after cycle. The total area of continent
-- is kept the same.

local abs, floor, max, min, sqrt, cos, sin, pi =
	math.abs, math.floor, math.max, math.min, math.sqrt, math.cos, math.sin, math.pi

local H = {}

local TW = 12      -- history replayed at most this long (12000 seeds)
local DT = 0.02    -- simulation step (20 seeds)
-- The history runs on a grid of its own, HR cells on a side for a square
-- world (other shapes keep the area), whatever the world's resolution, and
-- its results are resampled to the world's grid. The history is chaotic
-- (a coast a cell further out can start a collision earlier), so this is
-- what makes a world of the same extent the same at any resolution.
local HR = 1031
-- Lengths below are in cells of a grid of 2062 x 2062 and scaled to the
-- history grid (see L in H.run).
local REF = 2062
local F0 = 12      -- coarse grid for collisions: cells per coarse cell
local V00 = 500    -- typical plate speed, cells per unit of time
local MARGIN = 0.1
local WELD_TAU = 0.06   -- how fast colliding pieces stop pressing in
local REWORK = 0.8      -- time for the landforms to be reworked after a rift

function H.run(p, env)
	local FX, FY = env.X, env.Y
	-- (the shape rounded, so that worlds of one shape share a history grid)
	local asp = floor(FX / FY * 64 + 0.5) / 64
	local X = max(64, floor(HR * sqrt(asp) + 0.5))
	local Y = max(64, floor(HR / sqrt(asp) + 0.5))
	local N = X * Y
	-- cells of the history grid per cell of a 2062 x 2062 grid
	local L = sqrt(X * Y) / REF
	local F, V0 = F0 * L, V00 * L
	local smoothstep, log = env.smoothstep, env.log
	local noise_map, box_blur, distance_transform =
		env.noise_map, env.box_blur, env.distance_transform

	local T = max(p.age or 0, 0)
	local CY = p.cycle or 0
	if CY > 0 then CY = max(CY, 0.5) end
	-- (with a cycle, the replayed history starts at the start of a cycle)
	local TWc = CY > 0 and CY * math.ceil(TW / CY) or TW
	local T0 = floor(T / TWc) * TWc
	-- (the planet: the window, except for planets past the clock's range,
	-- which reuse its windows; see geoform/init.lua)
	local win = p.planet or floor(T / TWc)
	local seed = p.seed + 7919 * (win % 2147483647)
	local area = p.continental * 0.64
	local R0 = sqrt(area / pi) * sqrt(X * Y)
	log(("plate history: time %.3f"):format(T))

	local wsx = noise_map(X, Y, seed + 31, 0.35 * X, 3, 0.5)
	local wsy = noise_map(X, Y, seed + 32, 0.35 * X, 3, 0.5)
	local lob = noise_map(X, Y, seed + 33, 0.18 * X, 4, 0.5)
	local rwx = noise_map(X, Y, seed + 34, 0.05 * X, 4, 0.55)
	local rwy = noise_map(X, Y, seed + 35, 0.05 * X, 4, 0.55)
	local WA, WR, WR2 = 0.22 * R0, 0.2 * R0, 0.05 * R0

	local function cidx(x, y)
		x = min(max(floor(x + 0.5), 0), X - 1)
		y = min(max(floor(y + 0.5), 0), Y - 1)
		return y * X + x + 1
	end
	-- the warp noises, turned a different way for every epoch, so each
	-- rift and each reshaping of the coasts follows new lines
	-- (eidx_for(e) returns eidx with e fixed, the rotation worked out once)
	local function eidx_for(e)
		if e == 0 then return cidx end
		local a = e * 2.39996
		local c, s = cos(a), sin(a)
		local hx, hy = X / 2, Y / 2
		return function(x, y)
			local dx, dy = x - hx, y - hy
			return cidx(hx + dx * c - dy * s, hy + dx * s + dy * c)
		end
	end

	local r0 = PcgRandom(seed + 9191)
	local function rnd0() return r0:next(0, 1000000) / 1000000 end
	local NC0 = p.continents or 0
	if NC0 < 1 then
		local r = rnd0()
		NC0 = r < 0.25 and 2 or r < 0.6 and 3 or r < 0.85 and 4 or 1
		if CY > 0 and NC0 == 1 then NC0 = 3 end -- (a cycle starts with a rift)
	end
	local cx0 = X * (0.5 + (rnd0() - 0.5) * 0.06)
	local cy0 = Y * (0.5 + (rnd0() - 0.5) * 0.06)

	---------------------------------------------------------------------
	-- Pieces and groups
	---------------------------------------------------------------------
	-- Work arrays reused from epoch to epoch (filling a fresh table of N
	-- entries costs more than most of the work done with it). 'spare' holds
	-- the maps of the epoch before the current one, free for the next.
	local BUF = {bisect = {}, isl = {}, dist = {}, near = {}, open_sea = {}, q = {},
		fill = {}, GR = {}}
	local spare = nil
	local function spare_map(name)
		local m = spare and spare[name]
		if m then spare[name] = nil; return m end
		return {}
	end

	local pieces = {}  -- see new_piece
	local B            -- base map of the current epoch
	local epoch = win * 100

	local function new_piece(label, born, rifted)
		local pc = {label = label, born = born, rifted = rifted,
			sx = 0, sy = 0, cx = 0, cy = 0, th = 0, c = 1, s = 0,
			vx = 0, vy = 0, w = 0, tw = -1e9, area = 0, rad = 0,
			group = label, phase = 0, wseed = 0}
		pieces[label] = pc
		return pc
	end

	-- pivot, extent and area of every piece from the base map labels
	local function measure_pieces()
		local sx, sy, n = {}, {}, {}
		for _, pc in pairs(pieces) do sx[pc.label], sy[pc.label], n[pc.label] = 0, 0, 0 end
		local FR, SC = B.FR, B.SC
		for y = 0, Y - 1 do
			for x = 0, X - 1 do
				local i = y * X + x + 1
				local k = FR[i]
				if k > 0 and SC[i] > 0 then
					sx[k], sy[k], n[k] = sx[k] + x, sy[k] + y, n[k] + 1
				end
			end
		end
		for _, pc in pairs(pieces) do
			local k = pc.label
			if n[k] > 0 then pc.sx, pc.sy = sx[k] / n[k], sy[k] / n[k] end
			pc.area = n[k]
			pc.rad = 0
		end
		for y = 0, Y - 1, 2 do
			for x = 0, X - 1, 2 do
				local i = y * X + x + 1
				local k = FR[i]
				if k > 0 then
					local pc = pieces[k]
					if pc then
						local d = sqrt((x - pc.sx) ^ 2 + (y - pc.sy) ^ 2)
						if d > pc.rad then pc.rad = d end
					end
				end
			end
		end
		for _, pc in pairs(pieces) do
			pc.rad = pc.rad + 3 * L
			pc.cx, pc.cy = pc.sx, pc.sy -- the base map is the world now
			pc.th, pc.c, pc.s = 0, 1, 0
		end
		-- coarse labels for collisions
		local Xc, Yc = math.ceil(X / F), math.ceil(Y / F)
		local CL = {}
		for cy = 0, Yc - 1 do
			for cx = 0, Xc - 1 do
				local i = cidx(cx * F + F / 2, cy * F + F / 2)
				CL[cy * Xc + cx + 1] = SC[i] > 0 and FR[i] or 0
			end
		end
		B.CL, B.Xc, B.Yc = CL, Xc, Yc
		for k in pairs(n) do if n[k] == 0 then pieces[k] = nil end end
	end

	-- world -> base map position for a piece
	local function to_base(pc, x, y)
		local qx, qy = x - pc.cx, y - pc.cy
		return pc.sx + qx * pc.c + qy * pc.s, pc.sy - qx * pc.s + qy * pc.c
	end

	---------------------------------------------------------------------
	-- Drawing the world from the pieces (full resolution)
	---------------------------------------------------------------------
	-- Outputs: SC (land strength), PK (piece), BO (base map cell), O0
	-- (where the ground began), SUs/SUt (suture strength and time), RE
	-- (distance to the newest rift), FIP (cell in the previous epoch's map)
	local function render(t, out)
		local SCo, PKo, BOo = out.SC, out.PK, out.BO
		local O0o, SUo, STo, REo, FPo = out.O0, out.SUs, out.SUt, out.RE, out.FIP
		local BAo, BTo = out.BA, out.BT
		local OV, OT = out.OV, out.OT
		local age = t - B.Te
		local open = smoothstep(0.015, 0.06, age)
		local wr = B.e0 and 1 or smoothstep(0, REWORK, age)
		local SCb, FRb, REb, Pb = B.SC, B.FR, B.RE, B.P
		local list = {}
		for _, pc in pairs(pieces) do list[#list + 1] = pc end
		table.sort(list, function(a, b) return a.label < b.label end)
		for i = 1, N do
			SCo[i], PKo[i], BOo[i], OV[i] = -1, 0, i, 0
		end
		for _, pc in ipairs(list) do
			local k = pc.label
			local x0 = max(0, floor(pc.cx - pc.rad))
			local x1 = min(X - 1, floor(pc.cx + pc.rad) + 1)
			local y0 = max(0, floor(pc.cy - pc.rad))
			local y1 = min(Y - 1, floor(pc.cy + pc.rad) + 1)
			local cut = pc.rifted and pc.born == B.Te
			for y = y0, y1 do
				for x = x0, x1 do
					local ox, oy = to_base(pc, x, y)
					if ox >= 0 and oy >= 0 and ox <= X - 1 and oy <= Y - 1 then
						local bo = floor(oy + 0.5) * X + floor(ox + 0.5) + 1
						if FRb[bo] == k then
							local v = SCb[bo]
							-- coasts reshaped since the rift (shelves flooded
							-- or exposed); the total area kept by B.delta
							local pv = Pb[bo]
							if v > -0.45 and v < 0.45 then v = v + wr * pv end
							v = v + wr * B.delta
							if cut and open > 0 then
								local ve = (REb[bo] - 3 * L) / (0.07 * R0) + (1 - open) * 3
								if ve < v then v = ve end
							end
							local i = y * X + x + 1
							if v > 0 then OV[i] = OV[i] + 1 end
							if v > SCo[i] then
								if v > 0 and SCo[i] > 0 then
									-- two pieces overlap: the newer weld wins the time
									OT[i] = max(OT[i] or -1e9, CY > 0 and (pc.fw or pc.tw) or pc.tw)
								end
								SCo[i], PKo[i], BOo[i] = v, k, bo
							elseif v > 0 and SCo[i] > 0 then
								OT[i] = max(OT[i] or -1e9, CY > 0 and (pc.fw or pc.tw) or pc.tw)
							end
						end
					end
				end
			end
		end
		-- inherited fields, and the sutures: old ones from the base map,
		-- new ones where pieces press into each other now
		local act = out.tmp1
		local O0b, OPb, SUsb, SUtb, BAb, BTb, Te = B.O0, B.OP, B.SUs, B.SUt, B.BA, B.BT, B.Te
		local newcut = {} -- per piece: rifted in this epoch
		for _, pc in ipairs(list) do newcut[pc.label] = pc.rifted and pc.born == Te or false end
		for i = 1, N do
			local bo = BOo[i]
			local k = PKo[i]
			if k > 0 then
				O0o[i], FPo[i] = O0b[bo], OPb[bo]
				SUo[i], STo[i] = SUsb[bo], SUtb[bo]
				BAo[i], BTo[i] = BAb[bo], BTb[bo]
				REo[i] = newcut[k] and REb[bo] or 1e9
			else
				O0o[i], FPo[i], SUo[i], STo[i], REo[i] = i, i, 0, -1e9, 1e9
				BAo[i], BTo[i] = 0, -1e9
			end
			act[i] = OV[i] >= 2 and 1 or 0
		end
		for _ = 1, 2 do box_blur(act, out.tmp2, X, Y, max(1, floor(9 * L + 0.5))) end
		for i = 1, N do
			local a = min(act[i] * 2.5, 1)
			if a > 0.02 and a >= SUo[i] then
				-- (time of the collision: the latest weld nearby)
				local tw = OT[i]
				SUo[i], STo[i] = a, tw or t
			end
		end
		for i in pairs(OT) do OT[i] = nil end
		return open
	end

	local function new_out()
		return {SC = {}, PK = {}, BO = {}, O0 = {}, SUs = {}, SUt = {}, RE = {}, BA = {}, BT = {},
			FIP = {}, OV = {}, OT = {}, tmp1 = {}, tmp2 = {}}
	end

	---------------------------------------------------------------------
	-- A new epoch: the land drawn into a new base map, the rifting
	-- continent (group 'rg', or the whole first supercontinent) cut into
	-- pieces along new warped lines; every other continent one piece.
	---------------------------------------------------------------------
	local A0 -- area of continent to keep
	local function cut_epoch(t, SCn, GRn, O0n, OPn, SUn, STn, BAn, BTn, rg, nc, first)
		epoch = epoch + 1
		local e = epoch - win * 100
		local rr = PcgRandom(seed + 9191 + 7919 * e)
		local function rnd() return rr:next(0, 1000000) / 1000000 end
		local isl = BUF.isl
		for i = 1, N do isl[i] = SCn[i] > 0 end
		local dist, near = distance_transform(X, Y, isl, BUF.dist, BUF.near)
		-- the rifting continent: its centre and size
		local gx, gy, gn = 0, 0, 0
		for y = 0, Y - 1, 2 do
			for x = 0, X - 1, 2 do
				local i = y * X + x + 1
				if SCn[i] > 0 and GRn[i] == rg then gx, gy, gn = gx + x, gy + y, gn + 1 end
			end
		end
		gx, gy = gx / max(gn, 1), gy / max(gn, 1)
		local Rg = sqrt(gn * 4 / pi)
		-- rift centres: land cells of the continent, spread out (a rift
		-- runs between them), so pieces are big, irregular blocks
		-- (on a lattice fixed in the world, the same at any resolution)
		local cand = {}
		local st = 8 * L
		for b = 0, math.ceil(Y / st) - 1 do
			local y = floor(b * st)
			for a = 0, math.ceil(X / st) - 1 do
				local x = floor(a * st)
				local i = y * X + x + 1
				if SCn[i] > 0.15 and GRn[i] == rg then cand[#cand + 1] = {x = x, y = y} end
			end
		end
		local seeds = {}
		local spacing = Rg * (nc == 2 and 0.9 or 0.75)
		for _ = 1, 400 do
			if #seeds >= nc or #cand == 0 then break end
			local c = cand[rr:next(1, #cand)]
			local ok = true
			for _, s in ipairs(seeds) do
				if (s.x - c.x) ^ 2 + (s.y - c.y) ^ 2 < spacing * spacing then ok = false; break end
			end
			if ok then seeds[#seeds + 1] = c end
			if _ % 100 == 0 then spacing = spacing * 0.8 end
		end
		while #seeds < nc do
			local a = rnd() * 2 * pi
			seeds[#seeds + 1] = {x = gx + cos(a) * 0.4 * Rg, y = gy + sin(a) * 0.4 * Rg}
		end
		-- labels: continents other than the rifting one keep together
		local old_groups = {}
		local FRn, REn = spare_map("FR"), spare_map("RE")
		local nextl = 0
		local labels_of = {}
		local function label_for_group(g)
			local l = labels_of[g]
			if not l then
				nextl = nextl + 1
				l = nextl
				labels_of[g] = l
				old_groups[l] = g
			end
			return l
		end
		local riftl = {}
		for k = 1, nc do nextl = nextl + 1; riftl[k] = nextl end
		local eidx_e, eidx_p = eidx_for(e), eidx_for(e + 37)
		for y = 0, Y - 1 do
			for x = 0, X - 1 do
				local i = y * X + x + 1
				local src = near[i]
				if src ~= 0 and dist[i] <= 40 * L then
					local g = GRn[src]
					if g == rg then
						local ci = eidx_e(x, y)
						local wx = x + wsx[ci] * WR + rwx[ci] * WR2
						local wy = y + wsy[ci] * WR + rwy[ci] * WR2
						local d1, d2, l1 = 1e30, 1e30, 1
						for k = 1, nc do
							local dd = (wx - seeds[k].x) ^ 2 + (wy - seeds[k].y) ^ 2
							if dd < d1 then d2, d1, l1 = d1, dd, k elseif dd < d2 then d2 = dd end
						end
						FRn[i] = riftl[l1]
						REn[i] = nc > 1 and (sqrt(d2) - sqrt(d1)) * 0.5 or 1e9
					else
						FRn[i] = label_for_group(g)
						REn[i] = 1e9
					end
				else
					FRn[i], REn[i] = 0, 1e9
				end
			end
		end
		-- coasts to come: a new pattern of shelves flooded and exposed
		local Pn = spare_map("P")
		for y = 0, Y - 1 do
			for x = 0, X - 1 do
				local i = y * X + x + 1
				local ci = eidx_p(x, y)
				Pn[i] = 0.16 * lob[ci] + 0.08 * rwx[ci]
			end
		end
		-- keep the area of continent: the shift that, with the new coasts
		-- in full, leaves A0 cells of land
		-- (a bisection on the shift; after each step, cells that count at
		-- every shift still possible, or at none, are set aside, so each
		-- step only looks at the cells still in doubt)
		local delta = 0
		if A0 then
			local V, nv = BUF.bisect, 0
			for i = 1, N do
				if FRn[i] > 0 then
					local v = SCn[i]
					if v > -0.45 and v < 0.45 then v = v + Pn[i] end
					nv = nv + 1
					V[nv] = v
				end
			end
			local lo, hi = -0.4, 0.4
			local always = 0 -- cells that count at any shift in [lo, hi]
			for _ = 1, 22 do
				local mid = (lo + hi) / 2
				local cnt = always
				for k = 1, nv do
					if V[k] + mid > 0 then cnt = cnt + 1 end
				end
				if cnt < A0 then lo = mid else hi = mid end
				local m = 0
				for k = 1, nv do
					local v = V[k]
					if v + lo > 0 then
						always = always + 1
					elseif v + hi > 0 then
						m = m + 1
						V[m] = v
					end
				end
				nv = m
			end
			delta = (lo + hi) / 2
		end
		local oldB = B
		spare = oldB
		B = {SC = SCn, FR = FRn, RE = REn, P = Pn, O0 = O0n, OP = OPn, SUs = SUn, SUt = STn,
			BA = BAn, BT = BTn,
			Te = t, e0 = first, delta = delta, e = e}
		-- carry the old pieces' motion over to the continents they formed
		local oldp = pieces
		pieces = {}
		local gvel = {}
		if oldB then
			local sum = {}
			for _, pc in pairs(oldp) do
				local g = pc.group
				local s = sum[g] or {0, 0, 0, -1e9, 0}
				s[1], s[2], s[3] = s[1] + pc.vx * pc.area, s[2] + pc.vy * pc.area, s[3] + pc.area
				s[4] = max(s[4], pc.tw)
				s[5] = s[5] + pc.wseed
				sum[g] = s
			end
			for g, s in pairs(sum) do
				gvel[g] = {s[1] / max(s[3], 1), s[2] / max(s[3], 1), s[4], s[5]}
			end
		end
		for l, g in pairs(old_groups) do
			local pc = new_piece(l, t, false)
			local gv = gvel[g] or {0, 0, -1e9, 0}
			pc.vx, pc.vy, pc.tw, pc.wseed = gv[1], gv[2], gv[3], gv[4] + l
		end
		local gv = gvel[rg] or {0, 0, -1e9, 0}
		for k = 1, nc do
			local pc = new_piece(riftl[k], t, nc > 1)
			pc.vx, pc.vy = gv[1], gv[2]
			pc.wseed = rnd() * 1000
			pc.kick = nc > 1 and {gx, gy, V0 * (1.1 + 0.5 * rnd())} or nil
		end
		measure_pieces()
		for _, pc in pairs(pieces) do
			if pc.kick then
				-- pushed away from the middle of the old continent
				local dx, dy = pc.sx - pc.kick[1], pc.sy - pc.kick[2]
				local l = sqrt(dx * dx + dy * dy)
				pc.kdx, pc.kdy, pc.ksp = dx / max(l, 1), dy / max(l, 1), pc.kick[3]
				pc.kick = nil
			end
			pc.w = (rnd() - 0.5) * 0.5
		end
		log(("epoch %d at time %.2f: %d piece(s) rifted, %d other continent(s)"):format(
			e, t, nc, nextl - nc))
	end

	---------------------------------------------------------------------
	-- The first supercontinent (and small continental islands offshore)
	---------------------------------------------------------------------
	do
		local SCn, GRn, O0n, OPn, SUn, STn, BAn, BTn = {}, {}, {}, {}, {}, {}, {}, {}
		for y = 0, Y - 1 do
			for x = 0, X - 1 do
				local i = y * X + x + 1
				local ux, uy = x + wsx[i] * WA - cx0, y + wsy[i] * WA - cy0
				SCn[i] = 1 - sqrt(ux * ux + uy * uy) / R0 + 0.45 * lob[i]
				GRn[i], O0n[i], OPn[i], SUn[i], STn[i] = 1, i, i, 0, -1e9
				BAn[i], BTn[i] = 0, -1e9
			end
		end
		local nis = floor((p.islands or 1) * 9 + 0.5)
		local gi = 1
		for _ = 1, nis do
			for _ = 1, 60 do
				local ix, iy = floor((0.12 + 0.76 * rnd0()) * X), floor((0.12 + 0.76 * rnd0()) * Y)
				local ri = (0.012 + 0.035 * rnd0()) * X
				if SCn[iy * X + ix + 1] < -0.5 then
					gi = gi + 1
					local e = math.ceil(ri * 1.8)
					for y = max(0, iy - e), min(Y - 1, iy + e) do
						for x = max(0, ix - e), min(X - 1, ix + e) do
							local i = y * X + x + 1
							local dx, dy = x + wsx[i] * ri * 0.5 - ix, y + wsy[i] * ri * 0.5 - iy
							local v = 1 - sqrt(dx * dx + dy * dy) / ri + 0.4 * lob[i]
							if v > SCn[i] then SCn[i] = v; GRn[i] = gi end
						end
					end
					break
				end
			end
		end
		-- land stays with the blob it came from
		for i = 1, N do if SCn[i] <= 0 and GRn[i] ~= 1 and SCn[i] < -0.3 then GRn[i] = 1 end end
		A0 = 0
		for i = 1, N do if SCn[i] > 0 then A0 = A0 + 1 end end
		cut_epoch(T0, SCn, GRn, O0n, OPn, SUn, STn, BAn, BTn, 1, NC0, true)
		-- islands drift off on their own
		for _, pc in pairs(pieces) do
			if not pc.rifted and pc.area > 0 and pc.area < A0 * 0.2 then
				local a = rnd0() * 2 * pi
				local sp = V0 * (0.4 + 0.5 * rnd0())
				pc.vx, pc.vy = cos(a) * sp, sin(a) * sp
				pc.wseed = rnd0() * 1000
			end
		end
	end

	---------------------------------------------------------------------
	-- Motion
	---------------------------------------------------------------------
	local function groups()
		local gs = {}
		for _, pc in pairs(pieces) do
			local g = gs[pc.group]
			if not g then g = {members = {}, area = 0, vx = 0, vy = 0, tw = -1e9}; gs[pc.group] = g end
			g.members[#g.members + 1] = pc
			g.area = g.area + pc.area
			g.vx, g.vy = g.vx + pc.vx * pc.area, g.vy + pc.vy * pc.area
			g.tw = max(g.tw, pc.tw)
		end
		for _, g in pairs(gs) do
			g.vx, g.vy = g.vx / max(g.area, 1), g.vy / max(g.area, 1)
			table.sort(g.members, function(a, b) return a.label < b.label end)
		end
		return gs
	end

	local Xc, Yc = B.Xc, B.Yc
	local occ, bbox = {}, {}
	local packed = {} -- coarse cells a piece shares with others of its continent
	-- coarse occupancy: who covers each coarse cell; contacts between groups
	local function occupy()
		for i = 1, Xc * Yc do occ[i] = 0 end
		local contact = {}
		for g in pairs(bbox) do bbox[g] = nil end
		for k in pairs(packed) do packed[k] = nil end
		local CL = B.CL
		local list = {}
		for _, pc in pairs(pieces) do list[#list + 1] = pc end
		table.sort(list, function(a, b) return a.label < b.label end)
		for _, pc in ipairs(list) do
			local r = pc.rad / F + 1
			local ccx, ccy = pc.cx / F, pc.cy / F
			for cy = max(0, floor(ccy - r)), min(Yc - 1, floor(ccy + r) + 1) do
				for cx = max(0, floor(ccx - r)), min(Xc - 1, floor(ccx + r) + 1) do
					local ox, oy = to_base(pc, cx * F + F / 2, cy * F + F / 2)
					local bx, by = floor(ox / F), floor(oy / F)
					if bx >= 0 and by >= 0 and bx < Xc and by < Yc and CL[by * Xc + bx + 1] == pc.label then
						local ci = cy * Xc + cx + 1
						local o = occ[ci]
						if o ~= 0 then
							local op = pieces[o]
							local og = op and op.group
							-- (pieces of the same rift start out touching: they
							-- only collide once they have drifted apart)
							local sibs = op and op.rifted and pc.rifted and op.born == pc.born
								and not (op.apart and pc.apart)
							if og and og ~= pc.group and not sibs then
								local a, b = min(og, pc.group), max(og, pc.group)
								local key = a * 100000 + b
								contact[key] = (contact[key] or 0) + 1
							elseif og == pc.group then
								packed[o] = (packed[o] or 0) + 1
								packed[pc.label] = (packed[pc.label] or 0) + 1
							end
						end
						occ[ci] = pc.label
						local bb = bbox[pc.group]
						if not bb then bb = {1e9, 1e9, -1e9, -1e9}; bbox[pc.group] = bb end
						local wx, wy = cx * F, cy * F
						if wx < bb[1] then bb[1] = wx end
						if wy < bb[2] then bb[2] = wy end
						if wx > bb[3] then bb[3] = wx end
						if wy > bb[4] then bb[4] = wy end
					end
				end
			end
		end
		return contact
	end

	-- the plate cycle: phase within the cycle, where it started (the
	-- supercontinent's centre) and where the continents gather again
	local cyc = {cx = cx0, cy = cy0, gx = nil, gy = nil, n = 0, start = T0}
	local function phase(t) return CY > 0 and (t - T0) % CY or 0 end
	local function land_centre()
		local sx, sy, sa = 0, 0, 0
		for _, pc in pairs(pieces) do
			sx, sy, sa = sx + pc.cx * pc.area, sy + pc.cy * pc.area, sa + pc.area
		end
		return sx / max(sa, 1), sy / max(sa, 1)
	end

	local function move(t, dt)
		local gs = groups()
		local u = phase(t)
		if CY > 0 and u >= 0.5 * CY and not cyc.gx then
			-- the meeting point for the closing half: between the middle
			-- of the land and the middle of the map
			local lx, ly = land_centre()
			cyc.gx, cyc.gy = 0.5 * lx + 0.25 * X, 0.5 * ly + 0.25 * Y
			-- (sutures from here on date from their own collisions)
			for _, pc in pairs(pieces) do pc.fw = nil end
		end
		-- where every continent is (for spreading apart)
		local gc = {}
		if CY > 0 then
			for gid, g in pairs(gs) do
				local px, py = 0, 0
				for _, pc in ipairs(g.members) do px, py = px + pc.cx * pc.area, py + pc.cy * pc.area end
				gc[gid] = {px / max(g.area, 1), py / max(g.area, 1), g.area}
			end
		end
		for gid, g in pairs(gs) do
			-- the group's path curves slowly (a smooth wander per continent)
			local ws = g.members[1].wseed
			local turn = 0.45 * sin(t * 1.3 + ws) + 0.3 * sin(t * 0.47 + ws * 1.7)
			-- turned back near the map edge
			local ax, ay = 0, 0
			local bb = bbox[gid]
			if bb then
				local m = MARGIN * X
				local my = MARGIN * Y
				if bb[1] < m then ax = ax + 10 * V0 * (m - bb[1]) / m end
				if bb[3] > X - m then ax = ax - 10 * V0 * (bb[3] - (X - m)) / m end
				if bb[2] < my then ay = ay + 10 * V0 * (my - bb[2]) / my end
				if bb[4] > Y - my then ay = ay - 10 * V0 * (bb[4] - (Y - my)) / my end
			end
			-- big continents move more slowly
			local vt = V0 * min(1.2, (A0 * 0.3 / max(g.area, 1)) ^ 0.3)
			local multi = #g.members > 1
			-- the plate cycle: spreading out, then gathering
			local gather, gvx, gvy = 0, 0, 0
			if CY > 0 then
				local h = u / CY -- 0 .. 1 through the cycle
				local px, py = gc[gid][1], gc[gid][2]
				if h < 0.5 then
					-- away from the other continents (the bigger and nearer,
					-- the more), and towards the nearer pole (north and south
					-- are the map's top and bottom); easing off only as they
					-- reach their widest spread
					local rx, ry = 0, 0
					for og, o in pairs(gc) do
						if og ~= gid then
							local dx, dy = px - o[1], py - o[2]
							local d2 = dx * dx + dy * dy + (0.05 * X) ^ 2
							rx, ry = rx + o[3] * dx / d2, ry + o[3] * dy / d2
						end
					end
					local rl = sqrt(rx * rx + ry * ry)
					if rl > 1e-12 then rx, ry = rx / rl, ry / rl end
					if rl <= 1e-12 then rx, ry = (px - cyc.cx) / X, 0 end
					local dy = ry + 0.7 * (py >= Y / 2 and 1 or -1)
					local l = sqrt(rx * rx + dy * dy)
					local k = 1.8 * V0 * (1 - smoothstep(0.42, 0.5, h))
					if l > 1e-6 then ax, ay = ax + k * rx / l, ay + k * dy / l end
					gather = -0.5 -- (half the wander while spreading)
				elseif cyc.gx then
					-- the oceans close: head for the meeting point, arriving
					-- shortly before the end of the cycle
					gather = smoothstep(0.5, 0.68, h)
					local dx, dy = cyc.gx - px, cyc.gy - py
					local d = sqrt(dx * dx + dy * dy)
					local left = max(CY * (0.95 - h), 0.05)
					local sp = min(max(d / left, 0.15 * V0), 2 * V0)
					if d > 1e-6 then gvx, gvy = dx / d * sp, dy / d * sp end
				end
			end
			for _, pc in ipairs(g.members) do
				local vx, vy = pc.vx, pc.vy
				-- pressing together after a collision, slowly coming to rest
				if multi then
					local f = min(1, dt / WELD_TAU)
					vx, vy = vx + (g.vx - vx) * f, vy + (g.vy - vy) * f
					pc.w = pc.w * (1 - f)
				end
				-- just rifted: pushed apart from the rift (ridge push)
				if pc.rifted and not pc.apart and t - pc.born > (CY > 0 and 0.35 or 1.0) then
					pc.apart = true
				end
				if pc.ksp then
					local a = t - pc.born
					local k = smoothstep(0, 0.12, a) * (1 - smoothstep(0.25, 0.4, a))
					vx, vy = vx + pc.kdx * pc.ksp * k * dt / 0.12, vy + pc.kdy * pc.ksp * k * dt / 0.12
					if a > 0.4 then pc.ksp = nil end
				end
				local a = turn * dt * (gather < 0 and 0.5 or 1 - gather)
				local c, s = cos(a), sin(a)
				vx, vy = vx * c - vy * s, vx * s + vy * c
				vx, vy = vx + ax * dt, vy + ay * dt
				-- never off the map: at the very edge, no motion outwards
				if bb then
					local h = 0.35 * MARGIN
					if bb[1] < h * X and vx < 0 then vx = 0 end
					if bb[3] > X - h * X and vx > 0 then vx = 0 end
					if bb[2] < h * Y and vy < 0 then vy = 0 end
					if bb[4] > Y - h * Y and vy > 0 then vy = 0 end
				end
				local sp = sqrt(vx * vx + vy * vy)
				if sp > 1e-6 and not pc.ksp then
					local f = 1 + (vt / sp - 1) * min(1, dt / 0.5)
					vx, vy = vx * f, vy * f
				end
				if gather > 0 then
					local f = gather * min(1, dt / 0.12)
					vx, vy = vx + (gvx - vx) * f, vy + (gvy - vy) * f
					if multi then
						-- a welded piece keeps pressing in towards the meeting
						-- point until it is packed against the others (the
						-- crust between them folding up), so the land closes
						-- into one compact supercontinent
						-- (until it lies within a compact supercontinent of
						-- all the land around the meeting point; overlapping
						-- the others a lot slows it down)
						local dx, dy = cyc.gx - pc.cx, cyc.gy - pc.cy
						local d = sqrt(dx * dx + dy * dy)
						local Rt = 0.55 * sqrt(A0 / pi)
						local full = max(4, 0.25 * pc.area / (F * F))
						local push = smoothstep(Rt, Rt + 0.08 * X, d)
							* (1 - 0.8 * min(1, (packed[pc.label] or 0) / full))
						if d > 1e-6 and push > 0 then
							local sp = 0.7 * V0 * push * gather
							vx, vy = vx + dx / d * sp, vy + dy / d * sp
						end
					end
				end
				pc.vx, pc.vy = vx, vy
			end
		end
		for _, pc in pairs(pieces) do
			pc.cx, pc.cy = pc.cx + pc.vx * dt, pc.cy + pc.vy * dt
			pc.th = pc.th + pc.w * dt
			pc.c, pc.s = cos(pc.th), sin(pc.th)
		end
	end

	---------------------------------------------------------------------
	-- A sea trapped inside a continent (closed off by a collision) is no
	-- longer ocean: its floor stays low, a basin (BA, with the time BT),
	-- which holds a lake or dries out depending on the climate.
	---------------------------------------------------------------------
	local function close_pockets(SCn, GRn, BAn, BTn, t)
		local open_sea, q, qh = BUF.open_sea, BUF.q, 0
		for i = 1, N do open_sea[i] = false end
		local function push(i)
			if not open_sea[i] and SCn[i] <= 0 then open_sea[i] = true; qh = qh + 1; q[qh] = i end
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
		-- (fill: the cells marked -1, in order)
		local fill, nf = BUF.fill, 0
		for i = 1, N do
			if SCn[i] <= 0 and not open_sea[i] then
				-- (a trapped sea: its floor stays low, a basin)
				BAn[i], BTn[i] = 1, t
				SCn[i] = 0.12
				if GRn and GRn[i] == 0 then GRn[i] = -1 end
			end
			if GRn and GRn[i] == -1 then nf = nf + 1; fill[nf] = i end
		end
		-- (filled cells take the group of a land neighbour; a pass goes
		-- through the cells in order, each seeing the ones before it filled)
		for _ = 1, GRn and 40 or 0 do
			local m = 0
			for k = 1, nf do
				local i = fill[k]
				local x = (i - 1) % X
				local g = (x > 0 and GRn[i - 1] > 0 and GRn[i - 1])
					or (x < X - 1 and GRn[i + 1] > 0 and GRn[i + 1])
					or (i > X and GRn[i - X] > 0 and GRn[i - X])
					or (i <= N - X and GRn[i + X] > 0 and GRn[i + X])
				if g then GRn[i] = g else m = m + 1; fill[m] = i end
			end
			nf = m
			if nf == 0 then break end
		end
		for k = 1, nf do local i = fill[k]; GRn[i] = 0; SCn[i] = -0.01 end
	end

	---------------------------------------------------------------------
	-- Run the history
	---------------------------------------------------------------------
	local out = new_out()
	local t = T0
	local nsteps = floor((T - T0) / DT + 1e-9)
	occupy()
	local nweld, nrift = 0, 0
	for n = 1, nsteps do
		move(t, DT)
		t = T0 + n * DT
		local contact = occupy()
		-- collisions: groups in contact weld into one
		local keys = {}
		for key in pairs(contact) do keys[#keys + 1] = key end
		table.sort(keys)
		for _, key in ipairs(keys) do
			if contact[key] >= 2 then
				local a, b = floor(key / 100000), key % 100000
				local ga, gb
				for _, pc in pairs(pieces) do
					if pc.group == a then ga = true end
					if pc.group == b then gb = true end
				end
				if ga and gb then
					for _, pc in pairs(pieces) do
						if pc.group == b or pc.group == a then
							if pc.group == b then pc.group = a end
							pc.tw = t
							-- (with a plate cycle, a suture dates from when its
							-- piece first joined, not from the latest weld)
							pc.fw = pc.fw or t
						end
					end
					nweld = nweld + 1
				end
			end
		end
		-- rifting: a supercontinent once it has settled, or any large
		-- continent that has not rifted for a long time
		local gs = groups()
		local rg
		local age = t - B.Te
		local big, bigg = 0, nil
		local gids = {}
		for gid in pairs(gs) do gids[#gids + 1] = gid end
		table.sort(gids)
		local nc
		if CY == 0 then
			for _, gid in ipairs(gids) do
				local g = gs[gid]
				if g.area > big then big, bigg = g.area, gid end
				if age >= 1.0 and g.area >= 0.5 * A0 and t - g.tw >= 0.4 then rg = gid end
			end
			if not rg and age >= 3.0 and big >= 0.25 * A0 then rg = bigg end
		else
			local u = phase(t)
			local h = u / CY
			for _, gid in ipairs(gids) do
				local g = gs[gid]
				if g.area > big then big, bigg = g.area, gid end
			end
			if u < DT * 0.5 and t > cyc.start + DT * 0.5 then
				-- a new cycle: the supercontinent rifts
				rg = bigg
				local rr = PcgRandom(seed + 5151 + n)
				local r = rr:next(0, 999) / 1000
				nc = r < 0.3 and 2 or r < 0.75 and 3 or 4
				cyc.start, cyc.n, cyc.gx, cyc.gy = t, 0, nil, nil
				local gx, gy, ga = 0, 0, 0
				for _, pc in pairs(pieces) do
					if pc.group == rg then
						gx, gy, ga = gx + pc.cx * pc.area, gy + pc.cy * pc.area, ga + pc.area
					end
				end
				cyc.cx, cyc.cy = gx / max(ga, 1), gy / max(ga, 1)
			elseif h >= 0.1 and h <= 0.38 and age >= 0.06 * CY and cyc.n < 4 then
				-- spreading: the big continents rift again, into
				-- subcontinents (the biggest first)
				local best, ba = nil, 0.15 * A0
				for _, gid in ipairs(gids) do
					local g = gs[gid]
					if g.area >= ba and t - g.tw >= 0.1 then best, ba = gid, g.area end
				end
				if best then rg, nc, cyc.n = best, 2, cyc.n + 1 end
			end
		end
		if rg then
			render(t, out)
			local SCn, GRn, O0n, OPn = spare_map("SC"), BUF.GR, spare_map("O0"), spare_map("OP")
			local SUn, STn, BAn, BTn = spare_map("SUs"), spare_map("SUt"), spare_map("BA"), spare_map("BT")
			for i = 1, N do
				SCn[i] = out.SC[i]
				local k = out.PK[i]
				GRn[i] = k > 0 and pieces[k].group or 0
				O0n[i], OPn[i] = out.O0[i], out.BO[i]
				SUn[i], STn[i] = out.SUs[i], out.SUt[i]
				BAn[i], BTn[i] = out.BA[i], out.BT[i]
			end
			close_pockets(SCn, GRn, BAn, BTn, t)
			local rr = PcgRandom(seed + 4242 + n)
			local nc0 = rr:next(0, 2) == 0 and 3 or 2
			nc = nc or nc0
			cut_epoch(t, SCn, GRn, O0n, OPn, SUn, STn, BAn, BTn, rg, nc, false)
			nrift = nrift + 1
		end
	end
	-- the rest of the way to T
	local fr = T - t
	if fr > 1e-9 then move(t, fr) end
	local open = render(T, out)
	close_pockets(out.SC, nil, out.BA, out.BT, T)
	log(("history: %d collision(s), %d rift(s) since time %d"):format(nweld, nrift, T0))

	---------------------------------------------------------------------
	-- Results for the rest of the tectonics
	---------------------------------------------------------------------
	-- plates: one per continent (pieces still pressing together, faster
	-- than a fifth of plate speed relative to their continent, apart)
	local gs = groups()
	local plate_of, plates = {}, {}
	local gids = {}
	for gid in pairs(gs) do gids[#gids + 1] = gid end
	table.sort(gids)
	for _, gid in ipairs(gids) do
		local g = gs[gid]
		local main
		for _, pc in ipairs(g.members) do
			local dv = sqrt((pc.vx - g.vx) ^ 2 + (pc.vy - g.vy) ^ 2)
			if dv < 0.2 * V0 then
				if not main then
					plates[#plates + 1] = {members = {}, vx = g.vx, vy = g.vy}
					main = #plates
				end
				plate_of[pc.label] = main
				local m = plates[main].members
				m[#m + 1] = pc
			else
				plates[#plates + 1] = {members = {pc}, vx = pc.vx, vy = pc.vy}
				plate_of[pc.label] = #plates
			end
		end
	end
	local FR = {}
	local px, py, pn = {}, {}, {}
	for k = 1, #plates do px[k], py[k], pn[k] = 0, 0, 0 end
	local lx, ly, ln = 0, 0, 0
	for y = 0, Y - 1 do
		for x = 0, X - 1 do
			local i = y * X + x + 1
			local k = out.PK[i]
			local pl = k > 0 and plate_of[k] or 0
			FR[i] = pl
			if pl > 0 and out.SC[i] > 0 then
				px[pl], py[pl], pn[pl] = px[pl] + x, py[pl] + y, pn[pl] + 1
				lx, ly, ln = lx + x, ly + y, ln + 1
			end
		end
	end
	local frags = {}
	for k = 1, #plates do
		local pl = plates[k]
		local vx, vy = pl.vx / (700 * L), pl.vy / (700 * L)
		local vl = sqrt(vx * vx + vy * vy)
		if vl > 1.3 then vx, vy = vx * 1.3 / vl, vy * 1.3 / vl end
		frags[k] = {x = pn[k] > 0 and px[k] / pn[k] or X / 2, y = pn[k] > 0 and py[k] / pn[k] or Y / 2,
			vx = vx, vy = vy}
	end
	local age = T - B.Te
	local nrifted = 0
	for _, pc in pairs(pieces) do if pc.rifted and pc.born == B.Te then nrifted = nrifted + 1 end end

	---------------------------------------------------------------------
	-- Resampled to the world's grid
	---------------------------------------------------------------------
	-- (u, v: a world cell's position on the history grid; h: the nearest
	-- history cell)
	local kx, ky = X / FX, Y / FY
	local FN = FX * FY
	local HU, HV, HI = {}, {}, {}
	for y = 0, FY - 1 do
		local v = (y + 0.5) * ky - 0.5
		for x = 0, FX - 1 do
			local i = y * FX + x + 1
			local u = (x + 0.5) * kx - 0.5
			HU[i], HV[i], HI[i] = u, v, cidx(u, v)
		end
	end
	local function nearest(a)
		local o = {}
		for i = 1, FN do o[i] = a[HI[i]] end
		return o
	end
	-- bilinear; 'far' values (sentinels) are taken from the nearest cell
	local function linear(a, scale, far)
		local o = {}
		for i = 1, FN do
			local u = min(max(HU[i], 0), X - 1)
			local v = min(max(HV[i], 0), Y - 1)
			local x0, y0 = min(floor(u), X - 2), min(floor(v), Y - 2)
			local fx, fy = u - x0, v - y0
			local j = y0 * X + x0 + 1
			local a00, a10, a01, a11 = a[j], a[j + 1], a[j + X], a[j + X + 1]
			if far and (a00 >= far or a10 >= far or a01 >= far or a11 >= far) then
				local n = a[HI[i]]
				o[i] = n >= far and n or n * scale
			else
				o[i] = ((a00 * (1 - fx) + a10 * fx) * (1 - fy)
					+ (a01 * (1 - fx) + a11 * fx) * fy) * scale
			end
		end
		return o
	end
	-- a map of history cells (where the ground came from): carried over
	-- with the world cell's offset within its history cell, so the ground
	-- moves smoothly and not in blocks of history cells
	local function cells(a)
		local o = {}
		for i = 1, FN do
			local h = HI[i]
			local c = a[h]
			local hx = (h - 1) % X
			local hy = (h - 1 - hx) / X
			local cx = (c - 1) % X
			local cy = (c - 1 - cx) / X
			local fx = floor((cx + HU[i] - hx + 0.5) / kx)
			local fy = floor((cy + HV[i] - hy + 0.5) / ky)
			fx = min(max(fx, 0), FX - 1)
			fy = min(max(fy, 0), FY - 1)
			o[i] = fy * FX + fx + 1
		end
		return o
	end
	local L1 = 1 / sqrt(kx * ky) -- world cells per history cell
	for _, f in ipairs(frags) do f.x, f.y = (f.x + 0.5) / kx - 0.5, (f.y + 0.5) / ky - 0.5 end
	local hcx, hcy = ln > 0 and lx / ln or X / 2, ln > 0 and ly / ln or Y / 2
	return {
		SC = linear(out.SC, 1), FR = nearest(FR), frags = frags, nf = #plates, NC = #plates,
		OI = cells(out.O0),       -- where the ground began (ancient basement)
		FI = cells(out.BO),       -- its cell in this epoch's map
		FIP = cells(out.FIP),     -- and in the previous epoch's map
		rework = B.e0 and 1 or smoothstep(0, REWORK, age),
		seed_new = 1000 * (B.e + win * 100), seed_old = 1000 * (B.e - 1 + win * 100),
		SUs = linear(out.SUs, 1), SUt = nearest(out.SUt), RE = linear(out.RE, L1, 1e8), T = T,
		-- seas trapped between continents, and when
		BA = nearest(out.BA), BT = nearest(out.BT),
		open = open, cx = (hcx + 0.5) / kx - 0.5, cy = (hcy + 0.5) / ky - 0.5,
		R0 = R0 * L1, age = min(T, 1),
		lip = nrifted > 1 and smoothstep(0.004, 0.02, age) * (1 - 0.7 * smoothstep(0.06, 0.45, age)) or 0,
	}
end

return H
