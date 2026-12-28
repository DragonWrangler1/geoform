-- geoform_meanders/reaches.lua: at pregeneration, the meandering reaches
-- of the lowland rivers.
--
-- A river cell can meander where the river is at least 6 nodes wide, not
-- in a lake, a canyon or the sea, and its course falls gently (averaged
-- over 8 cells downstream). Such cells form reaches: chains from where
-- the river becomes eligible, or from a confluence of two eligible
-- rivers, down to where it stops being eligible or meets another reach.
-- The ends of a reach are cell corners of the grid and stay where they
-- are, so the river stays connected to the rest of the network.
--
-- Each reach's corner-to-corner course is smoothed and migrated
-- (migrate.lua) within its valley floor (where the ground stands at most
-- BANK nodes above the river), away from other rivers. Its cells get the
-- flag 1 in the cell map "meander": the mapgen does not draw the grid's
-- straight channel there but the meandering one, from the line list
-- "meanders" (JSON): per reach x, z (nodes), l (water level) and w
-- (half-width) per point; oxbow lakes the same; and connectors, short
-- channels from where a tributary meets the old course to the new one.

local migrate = dofile(core.get_modpath("geoform_meanders") .. "/migrate.lua")

local floor, max, min, abs, sqrt = math.floor, math.max, math.min, math.abs, math.sqrt

local HWMIN = 3       -- half-width, nodes
local SLOPE = 0.004   -- steepest fall that meanders (nodes per node)
-- highest ground the channel moves into, above the river: a cut bank
-- about as high as the channel is deep, at least BANK
local BANK = 3
local RATE = 0.07       -- largest sideways move per migration step, in widths
local CREEK = 2.5     -- half-width of the smallest river the meanders avoid

return function(ctx)
	local S, X, Y, log = ctx.settings, ctx.X, ctx.Y, ctx.log
	local model = ctx.model
	local dem, lakes, dirs, flow = model.dem, model.lakes, model.dirs, model.rivers
	local bs, sea, VS = S.blocksize, S.sea_level, S.vscale
	local N = X * Y
	local bank = BANK * VS

	-- the cell corners, as the mapgen places them
	local function decode(str, signed)
		local t = {}
		for i = 1, #str do
			local b = str:byte(i)
			if signed and b >= 128 then b = b - 256 end
			t[i] = b
		end
		return t
	end
	local offx = decode(ctx.maps.offset_x, true)
	local offy = decode(ctx.maps.offset_y, true)
	local can = ctx.maps.canyon and decode(ctx.maps.canyon, false)
	local mox = S.center and bs * X / 2 or 0
	local moz = S.center and bs * Y / 2 or 0
	local function vpos(i)
		local x = (i - 1) % X
		local y = (i - 1 - x) / X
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
		elig[i] = ok
		if ok then ne = ne + 1 end
	end
	-- each eligible cell's main donor: the eligible cell with the most
	-- flow draining into it (the main stem runs on through a confluence;
	-- the smaller river's reach ends there)
	local main, hasdon = {}, {}
	for i = 1, N do
		if elig[i] then
			local j = down(i)
			if j then
				hasdon[j] = true
				local m = main[j]
				if not m or abs(flow[i]) > abs(flow[m]) then main[j] = i end
			end
		end
	end

	-- reaches: from each cell with no eligible donor down the main stem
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
		if not suppressed[i] then
			local hw = hw_of(i)
			local j = hw >= CREEK and down(i)
			if j then
				local x1, z1 = vpos(i)
				local x2, z2 = vpos(j)
				add_seg(x1, z1, x2, z2, hw, j)
			end
		end
	end

	local lines, oxbows, connectors = {}, {}, {}
	local npts, t0 = 0, core.get_us_time()
	local sinsum = 0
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
		local cutb = max(bank, bank + 1.5 * 3 * S.riverbed_slope * hwm ^ 0.65 * VS)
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
			local level, hw
			if u <= 0 then level, hw = vl[1], vw[1]
			elseif u >= 1 then level, hw = vl[nv], vw[nv]
			else
				local lo, f = seg(u)
				level = vl[lo] + (vl[lo + 1] - vl[lo]) * f
				hw = vw[lo] + (vw[lo + 1] - vw[lo]) * f
			end
			if h > level + cutb then return false end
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
		local seed = cells[1] * 0.0137 + (ctx.seed or 0) % 10007
		-- gentler reaches wind more
		local fall = (vl[1] - vl[nv]) / total
		local target = 1.35 + 0.9 * (1 - min(fall / SLOPE, 1)) + 0.25 * (math.sin(seed * 91.7) * 0.5 + 0.5)
		local L, ox, sn = migrate({x = vx, z = vz, u = vu}, {W = W,
			steps = floor(3000 * 0.035 / RATE), rate = RATE, seed = seed,
			free = free, sinuosity = target})
		sinsum = sinsum + sn
		local pl, pw = {}, {}
		for k = 1, #L.x do pl[k], pw[k] = at(L.u[k], vl), at(L.u[k], vw) end
		local line = {x = L.x, z = L.z, l = pl, w = pw}
		lines[#lines + 1] = line
		npts = npts + #L.x
		for k = 1, #L.x - 1 do add_seg(L.x[k], L.z[k], L.x[k + 1], L.z[k + 1], pw[k], -ri) end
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
			local trib = false
			for d = 1, 4 do
				local x, y = (c - 1) % X - DX[d], floor((c - 1) / X) - DY[d]
				if x >= 0 and y >= 0 and x < X and y < Y then
					local t = y * X + x + 1
					if t ~= cells[k - 1] and down(t) == c and hw_of(t) > 0 then trib = true end
				end
			end
			if trib then
				local best, bd = 1, 1e30
				for q = 1, #L.x do
					local d = (L.x[q] - vx[k]) ^ 2 + (L.z[q] - vz[k]) ^ 2
					if d < bd then best, bd = q, d end
				end
				local w = 0
				for d = 1, 4 do
					local x, y = (c - 1) % X - DX[d], floor((c - 1) / X) - DY[d]
					if x >= 0 and y >= 0 and x < X and y < Y then
						local t = y * X + x + 1
						if t ~= cells[k - 1] and down(t) == c then w = max(w, hw_of(t)) end
					end
				end
				local l0 = vl[k]
				local l1 = min(pl[best], l0)
				w = max(w, 1)
				connectors[#connectors + 1] = {x = {vx[k], L.x[best]}, z = {vz[k], L.z[best]},
					l = {l0, l1}, w = {w, w}}
			end
		end
	end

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
	log(("meanders: %d reaches (%d cells eligible), %d points, mean sinuosity %.2f, %d oxbow lakes, %.1f s")
		:format(#reaches, ne, npts, #reaches > 0 and sinsum / #reaches or 0, #oxbows,
		(core.get_us_time() - t0) / 1e6))
end
