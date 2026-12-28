-- geoform_meanders/channels.lua: the meandering channels, a column pass
-- of one copy of the world grid (stage "base", right after the base
-- columns). The grid does not draw its own channel on the reaches that
-- meander (cell map "meander"); here each column near one of the lines
-- (grid map "meanders", see reaches.lua) gets the channel: a bed shaped as
-- the grid's rivers (river_style 2), the water at the line's level, low
-- banks that hold it (natural levees) and cut banks where the river runs
-- into higher ground. Oxbow lakes are shallower, still water. Columns are
-- measured where the horizontal warp put them, like the terrain around.

local floor, max, min, sqrt = math.floor, math.max, math.min, math.sqrt

local HC = 64 -- nodes per cell of the line index

local function build(G)
	local S = core.ipc_get("geoform:settings")
	local maps = core.ipc_get("geoform:maps")
	if not maps or not maps.meanders or not G.cell_map("meander", 1, false) then return false end
	local data = core.parse_json(maps.meanders)
	local BED_SCALE = 3 * S.riverbed_slope
	local function bed_depth(hw) return BED_SCALE * hw ^ 0.65 end

	-- index: segments by cell (each with the reach over its whole reach)
	local index = {}
	local function add(kind, t)
		local x, z, l, w = t.x, t.z, t.l, t.w
		for k = 1, #x - 1 do
			local s = {x[k], z[k], x[k + 1], z[k + 1], l[k], l[k + 1], max(w[k], w[k + 1]), kind,
				w[k], w[k + 1]}
			local e = s[7] + 6
			for cz = floor((min(s[2], s[4]) - e) / HC), floor((max(s[2], s[4]) + e) / HC) do
				for cx = floor((min(s[1], s[3]) - e) / HC), floor((max(s[1], s[3]) + e) / HC) do
					local key = cx * 1000003 + cz
					local b = index[key]
					if not b then b = {}; index[key] = b end
					b[#b + 1] = s
				end
			end
		end
	end
	for _, t in ipairs(data.lines or {}) do add(1, t) end
	for _, t in ipairs(data.connectors or {}) do add(1, t) end
	for _, t in ipairs(data.oxbows or {}) do add(2, t) end
	data = nil

	return function(ctx)
		local x0, z0, nx, nz = ctx.x0, ctx.z0, ctx.nx, ctx.nz
		-- any line near the area?
		local any = false
		for cz = floor((z0 - 64) / HC), floor((z0 + nz + 64) / HC) do
			for cx = floor((x0 - 64) / HC), floor((x0 + nx + 64) / HC) do
				if index[cx * 1000003 + cz] then any = true; break end
			end
			if any then break end
		end
		if not any then return end
		local H, WS, RD, RW, LK = ctx.H, ctx.WS, ctx.RD, ctx.RW, ctx.LK
		local sea = ctx.sea
		local PX, PZ = G.WBX, G.WBZ
		local warped = G.warped and G.warped()
		local j = 0
		for z = z0, z0 + nz - 1 do
			for x = x0, x0 + nx - 1 do
				j = j + 1
				local px, pz = x, z
				if warped then px, pz = PX[j], PZ[j] end
				local b = index[floor(px / HC) * 1000003 + floor(pz / HC)]
				if b then
					-- the nearest river segment, and the nearest oxbow
					local bd, bl, bw = 1e9, 0, 0
					local od, ol, ow = 1e9, 0, 0
					for k = 1, #b do
						local s = b[k]
						local x1, z1 = s[1], s[2]
						local dx, dz = s[3] - x1, s[4] - z1
						local l2 = dx * dx + dz * dz
						local t = l2 > 0 and ((px - x1) * dx + (pz - z1) * dz) / l2 or 0
						if t < 0 then t = 0 elseif t > 1 then t = 1 end
						local ex, ez = x1 + dx * t - px, z1 + dz * t - pz
						local w = s[9] + (s[10] - s[9]) * t
						-- (distance from the bank: negative inside)
						local d = sqrt(ex * ex + ez * ez) - w
						if s[8] == 1 then
							if d < bd then bd, bl, bw = d, s[5] + (s[6] - s[5]) * t, w end
						elseif d < od then
							od, ol, ow = d, s[5] + (s[6] - s[5]) * t, w
						end
					end
					if bd < 6 then
						local L = floor(bl)
						if bd < 0 then
							-- in the channel: steep banks, then a flat bed
							local u = min(-bd / bw, 1)
							local q = 1 - min(u / 0.45, 1)
							local depth = floor(1 + bed_depth(bw) * (1 - q * q))
							H[j] = min(H[j], L - depth)
							-- (the river's level, not the one the grid had
							-- for its own course; a lake's kept)
							if not LK[j] or WS[j] < L then WS[j] = L end
							RD[j], RW[j] = 0, bw
							LK[j] = false
						else
							-- the banks: at least a node above the water near
							-- the channel (unless the ground is far lower: the
							-- river reaching a lake or the sea), and cut
							-- banks into higher ground
							local h = H[j]
							if bd < 2 and h < L + 1 and h >= L - 2 then h = L + 1 end
							local cut = L + 1 + floor(bd)
							if h > cut + 3 then h = cut + 3 end
							H[j] = h
							-- (dry, unless in a lake or the sea)
							if not LK[j] and h >= sea and WS[j] > h then WS[j] = h end
							if bd < RD[j] then RD[j] = bd end
						end
					elseif od < 4 then
						local L = floor(ol)
						if od < -0.2 * ow then
							local u = min(-od / ow, 1)
							local depth = floor(1 + 0.5 * bed_depth(ow) * min(u / 0.5, 1))
							H[j] = min(H[j], L - depth)
							if not LK[j] or WS[j] < L then WS[j] = L end
							LK[j] = true
						elseif od < 1.5 and H[j] < L + 1 and H[j] >= L - 2 then
							H[j] = L + 1
						end
					end
				end
			end
		end
	end
end

-- (built on first use: the grid's maps are shared only once it is made)
return function(G)
	local pass
	return function(ctx)
		if pass == nil then pass = build(G) end
		if pass then pass(ctx) end
	end
end
