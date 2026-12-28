-- geoform_meanders/reaches.lua: at pregeneration, the meandering reaches
-- of the lowland rivers, and the floodplains they plane.
--
-- A river cell can meander where the river is at least 6 nodes wide, not
-- in a lake, a canyon or the sea, and its course falls gently (averaged
-- over 8 cells downstream). Such cells form reaches: chains from where
-- the river becomes eligible, or from a confluence of two eligible
-- rivers, down to where it stops being eligible or meets another reach.
-- The ends of a reach are cell corners of the grid and stay where they
-- are, so the river stays connected to the rest of the network.
--
-- The meanders are part of the erosion (run with mode "erosion" at its
-- steps, from 30% of the way through, once the valleys are graded): at
-- each step the reaches are found on the landscape of that step, and
-- each is migrated (migrate.lua) for a share of its steps, going on from
-- the course it had at the last step when the reach is still the same
-- (the same cells). The channel stays within its valley floor (where the
-- ground stands at most a cut bank above the river) and away from other
-- rivers, and planes the ground it sweeps over down to just above the
-- river: lateral erosion, which widens the valley floor into a
-- floodplain (so the later bends can grow larger). The ground taken is
-- carried off by the erosion's sediment transport like the rest.
--
-- With mode "maps", on the finished landscape, the reaches are found
-- again; those that are still the same go on from their course (its ends
-- moved onto the grid's final cell corners), for a last share of steps,
-- the others are migrated from the start. Their cells get the flag 1 in
-- the cell map "meander": the mapgen does not draw the grid's straight
-- channel there but the meandering one, from the line list "meanders"
-- (JSON): per reach x, z (nodes), l (water level) and w (half-width) per
-- point; oxbow lakes the same; and connectors, short channels from where
-- a tributary meets the old course to the new one.

local migrate = dofile(core.get_modpath("geoform_meanders") .. "/migrate.lua")

local floor, max, min, abs, sqrt = math.floor, math.max, math.min, math.abs, math.sqrt

local HWMIN = 3       -- half-width, nodes
local SLOPE = 0.004   -- steepest fall that meanders (nodes per node)
-- highest ground the channel moves into on the finished landscape, above
-- the river (during the erosion, more: see cutb)
local BANK = 3
local RATE = 0.07     -- largest sideways move per migration step, in widths
local CREEK = 2.5     -- half-width of the smallest river the meanders avoid
local FLOOD = 1       -- height of the planed floodplain above the river
local START = 0.3     -- share of the erosion before the meanders start
-- migration steps of a reach in all (at RATE)
local TOTAL = floor(3000 * 0.035 / RATE)

-- the reaches' migration states from the last erosion step (each with
-- the reach's corners: verts, cells then the last, and their vu)
local states = {}
local share -- migration steps per erosion step (and for the last one)
-- the meander belts: per cell the channels swept over, the reach that
-- swept it last (its corners and their vu) and where along it
local belt = {}

local function run(ctx, mode)
	local S, X, Y, log = ctx.settings, ctx.X, ctx.Y, ctx.log
	local erosion = mode == "erosion"
	local steps_now
	if erosion then
		local first = floor(START * ctx.niter) + 1
		if ctx.it < first then return end
		if ctx.it == first then
			states, belt = {}, {}
			share = math.ceil(TOTAL / (ctx.niter - first + 2))
		end
		steps_now = share
	end
	local model = ctx.model
	local dem, lakes, dirs, flow = model.dem, model.lakes, model.dirs, model.rivers
	local bs, sea, VS = S.blocksize, S.sea_level, S.vscale
	local N = X * Y
	local bank = BANK * VS

	-- the cell corners, as the mapgen places them (during the erosion: the
	-- grid's corners, before they are twisted)
	local function decode(str, signed)
		local t = {}
		for i = 1, #str do
			local b = str:byte(i)
			if signed and b >= 128 then b = b - 256 end
			t[i] = b
		end
		return t
	end
	local offx, offy, can
	if not erosion then
		offx = decode(ctx.maps.offset_x, true)
		offy = decode(ctx.maps.offset_y, true)
		can = ctx.maps.canyon and decode(ctx.maps.canyon, false)
	end
	local mox = S.center and bs * X / 2 or 0
	local moz = S.center and bs * Y / 2 or 0
	local function vpos(i)
		local x = (i - 1) % X
		local y = (i - 1 - x) / X
		if not offx then return (0.5 / 256 + x) * bs - mox, (0.5 / 256 + y) * bs - moz end
		return ((offx[i] + 0.5) / 256 + x) * bs - mox, ((offy[i] + 0.5) / 256 + y) * bs - moz
	end

	-- half-width in nodes, as grid.lua's river_width
	local min_catchment = S.min_catchment / (bs * bs)
	local wpower = S.river_widening_power
	local ref_catchment = 3600 / (bs * bs)
	local wfactor = 1 / (2 * bs * ref_catchment ^ wpower)
	local function hw_of(i)
		local f = abs(flow[i])
		if f < min_catchment then return 0 end
		return min(max(wfactor * f ^ wpower, 0.6 / bs), 1) * bs
	end
	-- (the least flow of a river HWMIN, and CREEK, wide)
	local function flow_for(hw) return max(min_catchment, ((hw / bs) / wfactor) ^ (1 / wpower)) * (1 - 1e-9) end
	local fmin, fcreek = flow_for(HWMIN), flow_for(CREEK)
	local DX = {0, 1, 0, -1}
	local DY = {1, 0, -1, 0}
	local function down(i)
		local d = dirs[i]
		if d < 1 or d > 4 then return nil end
		local x, y = (i - 1) % X + DX[d], floor((i - 1) / X) + DY[d]
		if x < 0 or y < 0 or x >= X or y >= Y then return nil end
		return y * X + x + 1
	end
	local function level(i) return max(dem[i], lakes[i]) end

	-- eligible cells
	local elig = {}
	local ne = 0
	for i = 1, N do
		local ok = false
		if abs(flow[i]) >= fmin then
			local h = dem[i]
			if h > sea + 0.5 and lakes[i] <= h + 0.5 and (not can or can[i] == 0) and hw_of(i) >= HWMIN then
				local j, k = i, 0
				while k < 8 do
					local nj = down(j)
					if not nj then break end
					j, k = nj, k + 1
				end
				if k > 0 then
					local fall = level(i) - level(j)
					ok = fall / (k * bs) <= SLOPE
				end
			end
		end
		if ok then elig[i] = true; ne = ne + 1 end
	end
	-- each eligible cell's main donor: the eligible cell with the most
	-- flow draining into it (the main stem runs on through a confluence;
	-- the smaller river's reach ends there)
	local main, hasdon = {}, {}
	for i in pairs(elig) do
		local j = down(i)
		if j then
			hasdon[j] = true
			local m = main[j]
			if not m or abs(flow[i]) > abs(flow[m]) or (abs(flow[i]) == abs(flow[m]) and i < m) then
				main[j] = i
			end
		end
	end

	-- reaches: from each cell with no eligible donor down the main stem
	-- (in cell order, so the order does not depend on the hash)
	local reaches = {}
	for i = 1, N do
		if elig[i] and not hasdon[i] and down(i) then
			local cells = {i}
			local c, j = i, down(i)
			while j and elig[j] and main[j] == c do
				cells[#cells + 1] = j
				c, j = j, down(j)
			end
			if j and #cells >= 4 then
				reaches[#reaches + 1] = {cells = cells, last = j}
			end
		end
	end

	-- terrain under a point (bilinear over the cells)
	local function terrain(x, z)
		local gx, gz = (x + mox) / bs, (z + moz) / bs
		local ix, iz = floor(gx), floor(gz)
		if ix < 0 or iz < 0 or ix >= X - 1 or iz >= Y - 1 then return 1e9, true end
		local fx, fz = gx - ix, gz - iz
		local i = iz * X + ix + 1
		local a = dem[i] + (dem[i + 1] - dem[i]) * fx
		local b = dem[i + X] + (dem[i + X + 1] - dem[i + X]) * fx
		local lake = lakes[i] > dem[i] + 0.5 or lakes[i + 1] > dem[i + 1] + 0.5
			or lakes[i + X] > dem[i + X] + 0.5 or lakes[i + X + 1] > dem[i + X + 1] + 0.5
		return a + (b - a) * fz, lake
	end

	-- other rivers: segments of the grid's channels (from a corner to the
	-- one downstream) outside the reaches, then the finished reaches
	local suppressed = {}
	for _, r in ipairs(reaches) do
		for _, c in ipairs(r.cells) do suppressed[c] = true end
	end
	local HC = 96
	local obst = {}
	local function okey(cx, cz) return cx * 1000003 + cz end
	local function add_seg(x1, z1, x2, z2, hw, tag)
		local s = {x1, z1, x2, z2, hw, tag}
		local e = hw + 40
		for cz = floor((min(z1, z2) - e) / HC), floor((max(z1, z2) + e) / HC) do
			for cx = floor((min(x1, x2) - e) / HC), floor((max(x1, x2) + e) / HC) do
				local k = okey(cx, cz)
				local b = obst[k]
				if not b then b = {}; obst[k] = b end
				b[#b + 1] = s
			end
		end
	end
	local function seg_dist(s, px, pz)
		local x1, z1, x2, z2 = s[1], s[2], s[3], s[4]
		local dx, dz = x2 - x1, z2 - z1
		local l2 = dx * dx + dz * dz
		local t = l2 > 0 and ((px - x1) * dx + (pz - z1) * dz) / l2 or 0
		if t < 0 then t = 0 elseif t > 1 then t = 1 end
		local ex, ez = x1 + dx * t - px, z1 + dz * t - pz
		return sqrt(ex * ex + ez * ez), t
	end
	-- (creeks are not in the way: the river cuts across them, and they
	-- run into it there)
	for i = 1, N do
		if abs(flow[i]) >= fcreek and not suppressed[i] then
			local hw = hw_of(i)
			local j = hw >= CREEK and down(i)
			if j then
				local x1, z1 = vpos(i)
				local x2, z2 = vpos(j)
				add_seg(x1, z1, x2, z2, hw, j)
			end
		end
	end

	-- ground swept by the channels (erosion): per cell, the lowest
	-- floodplain level a channel planed it to
	local planed = {}

	-- the earlier course over the most cells of a reach, if any: each
	-- earlier course is taken over by one reach
	local owner = {}
	for si, st in ipairs(states) do
		for k = 1, #st.verts - 1 do owner[st.verts[k]] = si end
	end
	local taken = {}
	local function earlier(cells)
		local count, best, bn = {}, nil, 2
		for _, c in ipairs(cells) do
			local si = owner[c]
			if si and not taken[si] then
				local n = (count[si] or 0) + 1
				count[si] = n
				if n > bn or (n == bn and best and si < best) then best, bn = si, n end
			end
		end
		if best then taken[best] = true; return states[best] end
	end
	-- An earlier course moved onto a reach: the part of it over the
	-- reach's corners (the longest run of them, its positions along the
	-- old course turned into positions along this one), with this reach's
	-- corner path before and after it, the ends moved onto this reach's
	-- ends (the move fading out over three widths).
	local function splice(st, verts, vx, vz, vu, W)
		local nv = #verts
		local pos = {}
		for k, c in ipairs(verts) do pos[c] = k end
		local ov, ovu = st.verts, st.vu
		local on = #ov
		local L = st.L
		local runs, cur_run = {}, nil
		local lo = 1
		local lastk
		for q = 1, #L.x do
			local u = L.u[q]
			while lo < on - 1 and ovu[lo + 1] <= u do lo = lo + 1 end
			local f = (u - ovu[lo]) / (ovu[lo + 1] - ovu[lo] + 1e-12)
			if f > 1 then f = 1 elseif f < 0 then f = 0 end
			local a, b = pos[ov[lo]], pos[ov[lo + 1]]
			if a and b == a + 1 then
				local k = a + f
				if not cur_run or not lastk or k < lastk then
					cur_run = {x = {}, z = {}, u = {}}
					runs[#runs + 1] = cur_run
				end
				local m = #cur_run.x + 1
				cur_run.x[m], cur_run.z[m], cur_run.u[m] = L.x[q], L.z[q], vu[a] + (vu[b] - vu[a]) * f
				lastk = k
			else
				cur_run, lastk = nil, nil
			end
		end
		local best
		for _, run in ipairs(runs) do
			if not best or #run.x > #best.x then best = run end
		end
		if not best or #best.x < 4 then return nil end
		local x, z, u = {}, {}, {}
		local u0, u1 = best.u[1], best.u[#best.u]
		for k = 1, nv do
			if vu[k] < u0 - 1e-9 then x[#x + 1], z[#z + 1], u[#u + 1] = vx[k], vz[k], vu[k] end
		end
		for m = 1, #best.x do x[#x + 1], z[#z + 1], u[#u + 1] = best.x[m], best.z[m], best.u[m] end
		for k = 1, nv do
			if vu[k] > u1 + 1e-9 then x[#x + 1], z[#z + 1], u[#u + 1] = vx[k], vz[k], vu[k] end
		end
		local n = #x
		local ax, az = vx[1] - x[1], vz[1] - z[1]
		local bx, bz = vx[nv] - x[n], vz[nv] - z[n]
		local s, fade = {0}, 3 * W
		for k = 2, n do s[k] = s[k - 1] + sqrt((x[k] - x[k - 1]) ^ 2 + (z[k] - z[k - 1]) ^ 2) end
		for k = 1, n do
			local wa = max(0, 1 - s[k] / fade)
			local wb = max(0, 1 - (s[n] - s[k]) / fade)
			x[k], z[k] = x[k] + ax * wa + bx * wb, z[k] + az * wa + bz * wb
		end
		-- (the length the course had before it meandered, for its
		-- sinuosity: as for the earlier reach, in proportion)
		local total = 0
		for k = 2, nv do total = total + sqrt((vx[k] - vx[k - 1]) ^ 2 + (vz[k] - vz[k - 1]) ^ 2) end
		return {L = {x = x, z = z, u = u}, oxbows = st.oxbows, it = st.it, smooth = true,
			L0 = st.L0 * total / st.total}
	end

	local lines, oxbows, connectors = {}, {}, {}
	local npts, t0 = 0, core.get_us_time()
	local sinsum, ncont = 0, 0
	local new_states = {}
	for ri, r in ipairs(reaches) do
		local cells = r.cells
		local vx, vz, vl, vw, vu = {}, {}, {}, {}, {}
		local inner = {} -- corners inside the reach (tributaries may join there)
		for k, c in ipairs(cells) do
			vx[k], vz[k] = vpos(c)
			vl[k], vw[k] = level(c), hw_of(c)
			if k > 1 then inner[c] = true end
		end
		local nv = #cells + 1
		vx[nv], vz[nv] = vpos(r.last)
		vl[nv], vw[nv] = level(r.last), vw[nv - 1]
		-- (levels never rise downstream)
		for k = 2, nv do if vl[k] > vl[k - 1] then vl[k] = vl[k - 1] end end
		local total = 0
		vu[1] = 0
		for k = 2, nv do
			total = total + sqrt((vx[k] - vx[k - 1]) ^ 2 + (vz[k] - vz[k - 1]) ^ 2)
			vu[k] = total
		end
		for k = 1, nv do vu[k] = vu[k] / total end
		-- (the segment of the old course at u: searched from the last one,
		-- as the calls go along the channel)
		local cur = 1
		local function seg(u)
			local lo = cur
			if vu[lo] > u then
				repeat lo = lo - 1 until vu[lo] <= u
			else
				while vu[lo + 1] <= u do lo = lo + 1 end
			end
			cur = lo
			return lo, (u - vu[lo]) / (vu[lo + 1] - vu[lo] + 1e-12)
		end
		local function at(u, arr)
			if u <= 0 then return arr[1] end
			if u >= 1 then return arr[nv] end
			local lo, f = seg(u)
			return arr[lo] + (arr[lo + 1] - arr[lo]) * f
		end
		local hwm = 0
		for k = 1, nv do hwm = hwm + vw[k] end
		hwm = hwm / nv
		local W = 2 * hwm
		-- free: on the valley floor, not in a lake or the sea, and away
		-- from other channels (tributaries joining this reach excepted)
		-- (during the erosion the channel cuts into the valley side, a cut
		-- bank about as high as the channel is deep, and planes it; on the
		-- finished landscape it stays on its floodplain)
		local cutb = erosion and bank + 1.5 * 3 * S.riverbed_slope * hwm ^ 0.65 * VS or bank
		local hwmax = 0
		for k = 1, nv do hwmax = max(hwmax, vw[k]) end
		-- the other channels near each FC-node square (made when first
		-- needed): those of its obstacle cell that can come within reach
		-- of a point in it, tributaries of this reach left out
		local FC = 16
		local near = {}
		local function nearby(fx, fz)
			local k = fx * 1000003 + fz
			local l = near[k]
			if l then return l end
			l = {}
			local b = obst[okey(floor(fx * FC / HC), floor(fz * FC / HC))]
			if b then
				local cx, cz = (fx + 0.5) * FC, (fz + 0.5) * FC
				local r0 = FC * 0.7072 + hwmax + 4
				for q = 1, #b do
					local s = b[q]
					if not inner[s[6]] and seg_dist(s, cx, cz) < s[5] + r0 then l[#l + 1] = s end
				end
			end
			near[k] = l
			return l
		end
		local function free(x, z, u)
			local h, lake = terrain(x, z)
			if lake or h < sea then return false end
			local lv, hw
			if u <= 0 then lv, hw = vl[1], vw[1]
			elseif u >= 1 then lv, hw = vl[nv], vw[nv]
			else
				local lo, f = seg(u)
				lv = vl[lo] + (vl[lo + 1] - vl[lo]) * f
				hw = vw[lo] + (vw[lo + 1] - vw[lo]) * f
			end
			if h > lv + cutb then return false end
			local b = nearby(floor(x / FC), floor(z / FC))
			for q = 1, #b do
				local s = b[q]
				-- (distance to the segment)
				local x1, z1 = s[1], s[2]
				local dx, dz = s[3] - x1, s[4] - z1
				local l2 = dx * dx + dz * dz
				local t = l2 > 0 and ((x - x1) * dx + (z - z1) * dz) / l2 or 0
				if t < 0 then t = 0 elseif t > 1 then t = 1 end
				local ex, ez = x1 + dx * t - x, z1 + dz * t - z
				if sqrt(ex * ex + ez * ez) < s[5] + hw + 4 then return false end
			end
			return true
		end
		-- lateral erosion: the cells under the channel (those whose centre
		-- is within its half-width, and the nearest) are planed to the
		-- floodplain
		local sweep
		local verts = {}
		for k, c in ipairs(cells) do verts[k] = c end
		verts[nv] = r.last
		if erosion then
			local flood = FLOOD * VS
			sweep = function(x, z, u)
				local gx, gz = (x + mox) / bs, (z + moz) / bs
				local t = at(u, vl) + flood
				local hw = at(u, vw) / bs
				local k = floor(hw + 0.5)
				local cx0, cz0 = floor(gx + 0.5), floor(gz + 0.5)
				for cz = cz0 - k, cz0 + k do
					for cx = cx0 - k, cx0 + k do
						if cx >= 0 and cz >= 0 and cx < X and cz < Y and
								(cx == cx0 and cz == cz0 or (cx - gx) ^ 2 + (cz - gz) ^ 2 <= hw * hw) then
							local c = cz * X + cx + 1
							local p = planed[c]
							if not p or t < p then
								planed[c] = t
								belt[c] = {verts, vu, u}
							end
						end
					end
				end
			end
		end
		local seed = cells[1] * 0.0137 + (ctx.seed or 0) % 10007
		-- gentler reaches wind more
		local fall = (vl[1] - vl[nv]) / total
		local target = 1.35 + 0.9 * (1 - min(fall / SLOPE, 1)) + 0.25 * (math.sin(seed * 91.7) * 0.5 + 0.5)
		local old = earlier(cells)
		local st = old and splice(old, verts, vx, vz, vu, W)
		local steps = steps_now or TOTAL
		if st then
			ncont = ncont + 1
			if not erosion then steps = share end
		end
		local L, ox, sn
		L, ox, sn, st = migrate({x = vx, z = vz, u = vu}, {W = W, steps = steps, rate = RATE,
			seed = seed, free = free, sweep = sweep, sinuosity = target}, st)
		st.verts, st.vu, st.total = verts, vu, total
		new_states[#new_states + 1] = st
		sinsum = sinsum + sn
		npts = npts + #L.x
		local pl, pw = {}, {}
		for k = 1, #L.x do pl[k], pw[k] = at(L.u[k], vl), at(L.u[k], vw) end
		for k = 1, #L.x - 1 do add_seg(L.x[k], L.z[k], L.x[k + 1], L.z[k + 1], pw[k], -ri) end
		if not erosion then
			lines[#lines + 1] = {x = L.x, z = L.z, l = pl, w = pw}
			for _, o in ipairs(ox) do
				local l, w = at(o.u, vl), at(o.u, vw)
				local ol, ow = {}, {}
				for k = 1, #o.x do ol[k], ow[k] = l, w end
				oxbows[#oxbows + 1] = {x = o.x, z = o.z, l = ol, w = ow}
			end
			-- tributaries joining at an inner corner: a connector from that
			-- corner to the nearest point of the new course
			for k = 2, nv - 1 do
				local c = cells[k]
				local w = 0
				local trib = false
				for d = 1, 4 do
					local x, y = (c - 1) % X - DX[d], floor((c - 1) / X) - DY[d]
					if x >= 0 and y >= 0 and x < X and y < Y then
						local t = y * X + x + 1
						if t ~= cells[k - 1] and down(t) == c and hw_of(t) > 0 then
							trib = true
							w = max(w, hw_of(t))
						end
					end
				end
				if trib then
					local best, bd = 1, 1e30
					for q = 1, #L.x do
						local d = (L.x[q] - vx[k]) ^ 2 + (L.z[q] - vz[k]) ^ 2
						if d < bd then best, bd = q, d end
					end
					local l0 = vl[k]
					local l1 = min(pl[best], l0)
					w = max(w, 1)
					connectors[#connectors + 1] = {x = {vx[k], L.x[best]}, z = {vz[k], L.z[best]},
						l = {l0, l1}, w = {w, w}}
				end
			end
		end
	end
	states = new_states
	local stats = ("%d reaches (%d continued, %d cells eligible), %d points, mean sinuosity %.2f")
		:format(#reaches, ncont, ne, npts, #reaches > 0 and sinsum / #reaches or 0)

	if erosion then
		-- plane the swept ground (not lakes or the sea)
		local np, vol = 0, 0
		for c, t in pairs(planed) do
			local h = dem[c]
			if h > t and h > sea and lakes[c] <= h + 0.5 then
				np, vol = np + 1, vol + (h - t)
				dem[c] = t
				-- (no lake here: its surface is the ground)
				lakes[c] = t
			end
		end
		log(("meanders, erosion step %d: %s; %d cells planed (mean %.1f nodes), %.1f s"):format(ctx.it, stats,
			np, vol / max(np, 1), (core.get_us_time() - t0) / 1e6))
		return
	end
	states = {}

	-- the flags, and the lines (rounded to 0.1 node)
	local flag = {}
	for i = 1, N do flag[i] = suppressed[i] and 1 or 0 end
	ctx.maps.meander = ctx.pack(flag, 1, false)
	local function round_line(t)
		for _, key in ipairs({"x", "z", "l", "w"}) do
			local a = t[key]
			for k = 1, #a do a[k] = floor(a[k] * 10 + 0.5) / 10 end
		end
		return t
	end
	for _, t in ipairs(lines) do round_line(t) end
	for _, t in ipairs(oxbows) do round_line(t) end
	for _, t in ipairs(connectors) do round_line(t) end
	ctx.maps.meanders = core.write_json({lines = lines, oxbows = oxbows, connectors = connectors})
	log(("meanders: %s, %d oxbow lakes, %.1f s"):format(stats, #oxbows, (core.get_us_time() - t0) / 1e6))
end

-- On the finished landscape (stage "landscape"): the meander belts are
-- planed to the floodplains of the rivers as they finally are (the
-- erosion went on cutting them down after each planing, which would
-- leave terraces). Returns whether the ground changed.
local function grade(ctx)
	local S = ctx.settings
	local model = ctx.model
	local dem, lakes = model.dem, model.lakes
	local sea = S.sea_level
	local flood = FLOOD * S.vscale
	local np = 0
	local levels = {} -- (per reach: its corners' levels now)
	for c, b in pairs(belt) do
		local verts, vu, u = b[1], b[2], b[3]
		local nv = #verts
		local vl = levels[verts]
		if not vl then
			vl = {}
			for k = 1, nv do
				local v = verts[k]
				vl[k] = max(dem[v], lakes[v])
				if k > 1 and vl[k] > vl[k - 1] then vl[k] = vl[k - 1] end
			end
			levels[verts] = vl
		end
		local lo = 1
		while lo < nv - 1 and vu[lo + 1] <= u do lo = lo + 1 end
		local f = (u - vu[lo]) / (vu[lo + 1] - vu[lo] + 1e-12)
		if f > 1 then f = 1 elseif f < 0 then f = 0 end
		local t = vl[lo] + (vl[lo + 1] - vl[lo]) * f + flood
		local h = dem[c]
		if h > t and h > sea and lakes[c] <= h + 0.5 then
			np = np + 1
			dem[c] = t
			lakes[c] = t
		end
	end
	belt = {}
	ctx.log(("meanders: %d cells of the floodplains graded to the rivers"):format(np))
	return np > 0
end

return {
	erosion = function(ctx) run(ctx, "erosion") end,
	landscape = grade,
	maps = function(ctx) run(ctx, "maps") end,
}
