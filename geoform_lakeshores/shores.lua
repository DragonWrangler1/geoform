-- geoform_lakeshores/shores.lua: irregular lake shores. Near a lake (not
-- the sea), the shore is warped sideways by smooth noise (bays and points
-- tens of nodes across: the ground is taken from up to ~16 columns away,
-- fading out away from the shore, near rivers and near other water), then
-- roughened a little up and down. Water follows: below the lake level is
-- lake, above is dry. Returns make(G), which builds the stream pass
-- ("shores" stage) for one copy of the world grid.

local floor = math.floor

local function smoothstep(a, b, x)
	local t = (x - a) / (b - a)
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	return t * t * (3 - 2 * t)
end

return function(G)
	-- noise maps by area size; also .sws (water level before the warp) and
	-- .smod (columns the warp changed)
	local shore_maps = {sws = {}, smod = {}}
	local SHX, SHZ, SHN, SHN2 = {}, {}, {}, {}
	local LLV, LLV2, SHH, SDS, OTH, OTH2 = {}, {}, {}, {}, {}, {}
	local SHORE_BAND = 26
	local SHORE_WARP = 16
	local function lake_shores(x0, z0, nx, nz, H, WS, RD, sea, INL)
		local n = nx * nz
		local SWS, SMOD = shore_maps.sws, shore_maps.smod
		local any = false
		for j = 1, n do
			local w = floor(WS[j])
			LLV2[j] = (w > H[j] and RD[j] > 1.5 and (w > sea or INL[j])) and w or false
			LLV[j] = false
		end
		-- lake cores: the same level all across a 5x5 patch
		for z = 2, nz - 3 do
			local r = z * nx
			for x = 2, nx - 3 do
				local j = r + x + 1
				local w = LLV2[j]
				if w then
					local ok = true
					for dz = -2, 2 do
						for dx = -2, 2 do
							if LLV2[j + dz * nx + dx] ~= w then ok = false end
						end
					end
					if ok then LLV[j] = w; any = true end
				end
			end
		end
		if not any then return end
		-- lake level carried out over the band (and over the rest of the lake)
		for _ = 1, SHORE_BAND + 2 do
			for j = 1, n do LLV2[j] = LLV[j] end
			for z = 1, nz - 2 do
				local r = z * nx
				for x = 1, nx - 2 do
					local j = r + x + 1
					if not LLV2[j] then
						local v = LLV2[j - 1] or LLV2[j + 1] or LLV2[j - nx] or LLV2[j + nx]
						if v then LLV[j] = v end
					end
				end
			end
		end
		-- distance to the shore (chamfer, both sides) and other water nearby
		for j = 1, n do
			local L = LLV[j]
			local w = floor(WS[j])
			local wet = w > H[j]
			SDS[j] = 1e9
			OTH[j] = wet and (not L or w ~= L or RD[j] <= 1.5)
			SHH[j] = H[j]
			SWS[j] = WS[j]
			SMOD[j] = false
		end
		for z = 1, nz - 2 do
			local r = z * nx
			for x = 1, nx - 2 do
				local j = r + x + 1
				local L = LLV[j]
				if L then
					local lk = floor(WS[j]) == L and H[j] < L
					for _, k in ipairs({j - 1, j + 1, j - nx, j + nx}) do
						local lk2 = LLV[k] == L and floor(WS[k]) == L and H[k] < L
						if lk2 ~= lk then SDS[j] = 0 end
					end
				end
			end
		end
		for _ = 1, 2 do
			for z = 1, nz - 1 do
				local r = z * nx
				for x = 1, nx - 2 do
					local j = r + x + 1
					local v = SDS[j]
					local c = SDS[j - nx] + 1; if c < v then v = c end
					c = SDS[j - 1] + 1; if c < v then v = c end
					c = SDS[j - nx - 1] + 1.414; if c < v then v = c end
					c = SDS[j - nx + 1] + 1.414; if c < v then v = c end
					SDS[j] = v
				end
			end
			for z = nz - 2, 0, -1 do
				local r = z * nx
				for x = nx - 2, 1, -1 do
					local j = r + x + 1
					local v = SDS[j]
					local c = SDS[j + nx] + 1; if c < v then v = c end
					c = SDS[j + 1] + 1; if c < v then v = c end
					c = SDS[j + nx + 1] + 1.414; if c < v then v = c end
					c = SDS[j + nx - 1] + 1.414; if c < v then v = c end
					SDS[j] = v
				end
			end
		end
		-- distance to other water (streams, ponds at other levels)
		for j = 1, n do OTH2[j] = OTH[j] and 0 or 1e9 end
		for _ = 1, 2 do
			for z = 1, nz - 1 do
				local r = z * nx
				for x = 1, nx - 2 do
					local j = r + x + 1
					local v = OTH2[j]
					local c = OTH2[j - nx] + 1; if c < v then v = c end
					c = OTH2[j - 1] + 1; if c < v then v = c end
					c = OTH2[j - nx - 1] + 1.414; if c < v then v = c end
					c = OTH2[j - nx + 1] + 1.414; if c < v then v = c end
					OTH2[j] = v
				end
			end
			for z = nz - 2, 0, -1 do
				local r = z * nx
				for x = nx - 2, 1, -1 do
					local j = r + x + 1
					local v = OTH2[j]
					local c = OTH2[j + nx] + 1; if c < v then v = c end
					c = OTH2[j + 1] + 1; if c < v then v = c end
					c = OTH2[j + nx + 1] + 1.414; if c < v then v = c end
					c = OTH2[j + nx - 1] + 1.414; if c < v then v = c end
					OTH2[j] = v
				end
			end
		end
		local key = nx * 65536 + nz
		local sm = shore_maps[key]
		if not sm then
			local size = {x = nx, y = nz, z = 1}
			local function np(seed, spread, oct, pers)
				return ValueNoiseMap({offset = 0, scale = 1, spread = {x = spread, y = spread, z = spread},
					seed = seed + G.seed_offset, octaves = oct, persistence = pers,
					lacunarity = 2}, size)
			end
			sm = {np(7313, 90, 2, 0.4), np(7314, 90, 2, 0.4), np(7311, 60, 3, 0.55),
				ValueNoiseMap({offset = 0.6, scale = 0.5, spread = {x = 300, y = 300, z = 300},
					seed = 7312 + G.seed_offset, octaves = 1, persistence = 0.5,
					lacunarity = 2}, size)}
			shore_maps[key] = sm
		end
		local p0 = {x = x0, y = z0}
		sm[1]:get_2d_map_flat(p0, SHX)
		sm[2]:get_2d_map_flat(p0, SHZ)
		sm[3]:get_2d_map_flat(p0, SHN)
		sm[4]:get_2d_map_flat(p0, SHN2)
		for z = 0, nz - 1 do
			local r = z * nx
			for x = 0, nx - 1 do
				local j = r + x + 1
				local L = LLV[j]
				-- (not on ground below the lake level that is not lake: that is
				-- land beyond the lake's outlet, lower than the lake)
				if L and OTH2[j] > 3 and not (SHH[j] < L and floor(SWS[j]) ~= L) then
					-- fades out away from the shore and towards other water
					local wgt = (1 - smoothstep(SHORE_BAND * 0.45, SHORE_BAND, SDS[j]))
						* smoothstep(3, 16, OTH2[j])
					if wgt > 0 then
						-- shore roughness, by area
						local a = SHN2[j]
						if a < 0.3 then a = 0.3 elseif a > 1.1 then a = 1.1 end
						-- sideways warp: sample the original ground
						local dx = SHX[j] * SHORE_WARP * 2.2 * a * wgt
						local dz = SHZ[j] * SHORE_WARP * 2.2 * a * wgt
						local sx, sz = x + dx, z + dz
						if sx < 0 then sx = 0 elseif sx > nx - 1.001 then sx = nx - 1.001 end
						if sz < 0 then sz = 0 elseif sz > nz - 1.001 then sz = nz - 1.001 end
						local ix, iz = floor(sx), floor(sz)
						local fx, fz = sx - ix, sz - iz
						local k = iz * nx + ix + 1
						local h = (SHH[k] * (1 - fx) + SHH[k + 1] * fx) * (1 - fz)
							+ (SHH[k + nx] * (1 - fx) + SHH[k + nx + 1] * fx) * fz
						-- a little up and down roughness at the waterline
						local t = h - L
						if t < 0 then t = -t end
						h = h + 5 * a * SHN[j] * wgt * (1 - smoothstep(2, 10, t))
						local nh = floor(h + 0.5)
						H[j] = nh
						if nh < L then WS[j] = L else WS[j] = nh end
						SMOD[j] = true
					end
				end
			end
		end
		-- The lake must stay held in: a warped column holding lake water next
		-- to lower dry ground would spill (a lake surface hanging over the
		-- slope below its outlet). Such columns get their original ground and
		-- water back, repeated until nothing spills; at worst the shore keeps
		-- its unwarped shape.
		for _ = 1, 2 * SHORE_BAND + 8 do
			local changed = false
			for z = 1, nz - 2 do
				local r = z * nx
				for x = 1, nx - 2 do
					local j = r + x + 1
					local L = LLV[j]
					if SMOD[j] and floor(WS[j]) == L and H[j] < L then
						for _, k in ipairs({j - 1, j + 1, j - nx, j + nx}) do
							if H[k] < L and floor(WS[k]) < L then
								H[j], WS[j], SMOD[j] = SHH[j], SWS[j], false
								changed = true
								break
							end
						end
					end
				end
			end
			if not changed then break end
		end
	end

	return function(ctx)
		lake_shores(ctx.x0, ctx.z0, ctx.nx, ctx.nz, ctx.H, ctx.WS, ctx.RD, ctx.sea, ctx.INL)
	end
end
