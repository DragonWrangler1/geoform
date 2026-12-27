-- geoform/grid.lua
-- Turns the pregenerated grid into column heights. Used by the mapgen
-- threads and by the server (spawn search). The polygon/river rendering is
-- mapgen_rivers' algorithm: each grid cell is an irregular quadrilateral
-- (corners offset by 'twist' so they follow the rivers), elevation is
-- interpolated inside it, and rivers run along its edges with a width that
-- grows with the catchment area upstream.

local G = {}

local floor, ceil, min, max, abs, sqrt = math.floor, math.ceil, math.min,
	math.max, math.abs, math.sqrt
local sbyte = string.byte
local msin, mcos = math.sin, math.cos

local modpath = core.ipc_get("geoform:modpath")
local CONF = dofile(modpath .. "/conf.lua")
local transform_quadri = dofile(modpath .. "/geometry.lua")
local S = core.ipc_get("geoform:settings")

G.sea = S.sea_level
G.vscale = S.vscale
G.noise_offset = S.noise_offset -- timeline worlds: the planet, not the world seed
local seedstr = tostring(core.get_mapgen_setting("seed") or "0")
G.seed_offset = S.noise_offset or (tonumber(seedstr:sub(-9)) or 0) % 1073741824
local blocksize = S.blocksize

G.GEO_VOLCANIC, G.GEO_CONE, G.GEO_RIFT, G.GEO_OROGEN = 1, 2, 4, 8
-- Ground below sea level that the sea does not reach: a basin closed off
-- from the ocean (dry, or holding its own lake at its own level).
G.GEO_INLAND = 128
-- per column of the extended area: inland (true) or not
local INL = {}

----------------------------------------------------------------------------
-- Grid access: maps are packed big-endian strings (shared via IPC);
-- values are decoded on first access and cached per thread.
----------------------------------------------------------------------------

local function loader(str, bytes, signed, conv)
	local half = 256 ^ bytes / 2
	local full = 256 ^ bytes
	return setmetatable({}, {__index = function(t, i)
		local o = (i - 1) * bytes + 1
		local n
		if bytes == 1 then
			n = sbyte(str, o)
		elseif bytes == 2 then
			local a, b = sbyte(str, o, o + 1)
			n = a * 256 + b
		else
			local a, b, c, d = sbyte(str, o, o + 3)
			n = ((a * 256 + b) * 256 + c) * 256 + d
		end
		if not n then return nil end
		if signed and n >= half then n = n - full end
		if conv then n = conv(n) end
		t[i] = n
		return n
	end})
end

local X, Z, dem, lakes, dirs, rivers, offset_x, offset_z, geo, meta
local ccan -- canyon depth map (nil in older worlds)
local ccrag -- crag potential, 0..255: young, glaciated mountains (nil in older worlds)
-- rock province per cell (geology.lua) and marsh wetness per cell (nil in
-- older worlds)
local crock, cwet
local cwup -- wettest humidity upstream of each cell, along the rivers
local cheat, chum, crain -- climate maps (nil in worlds made before the climate model)
local map_offset = {x = 0, z = 0}

local function offset_conv(o) return (o + 0.5) * (1 / 256) end

local loaded = false
local function load()
	loaded = true
	local maps = core.ipc_get("geoform:maps")
	meta = core.ipc_get("geoform:meta")
	X, Z = meta.X, meta.Y
	dem = loader(maps.dem, 2, true)
	lakes = loader(maps.lakes, 2, true)
	dirs = loader(maps.dirs, 1, false)
	rivers = loader(maps.rivers, 4, false)
	offset_x = loader(maps.offset_x, 1, true, offset_conv)
	offset_z = loader(maps.offset_y, 1, true, offset_conv)
	geo = loader(maps.geo, 1, false)
	if maps.wetup then cwup = loader(maps.wetup, 1, false) end
	if maps.heat and maps.humidity then
		cheat = loader(maps.heat, 1, false)
		chum = loader(maps.humidity, 1, false)
		if maps.rain then crain = loader(maps.rain, 1, false) end
	end
	if maps.canyon then ccan = loader(maps.canyon, 1, false) end
	if maps.crag then ccrag = loader(maps.crag, 1, false) end
	if maps.rock then crock = loader(maps.rock, 1, false) end
	if maps.wet then cwet = loader(maps.wet, 1, false) end
	if S.center then
		map_offset.x = blocksize * X / 2
		map_offset.z = blocksize * Z / 2
	end
	G.X, G.Z, G.meta = X, Z, meta
end

local function index(x, z) return z * X + x + 1 end

-- Climate: does this world have climate maps?
function G.has_climate()
	if not loaded then load() end
	return cheat ~= nil
end

-- Humidity of grid cell i. With land_coast_climate, a sea cell within 4
-- cells of land takes the humidity of the nearest land instead of the
-- climate model's fixed sea value (75), so a coast and the shallow sea off
-- it share the land's climate: a desert reaches the water as desert, not
-- through a strip of rainforest interpolated towards the sea.
G.chum_cache, G.chum_n = {}, 0
function G.cell_humidity(i)
	if not S.land_coast_climate or dem[i] > G.sea then return chum[i] end
	local v = G.chum_cache[i]
	if v then return v end
	local x, z = (i - 1) % X, floor((i - 1) / X)
	v = chum[i]
	for r = 1, 4 do
		-- (the land cells of the ring at distance r, by the max norm)
		local sum, n = 0, 0
		for dz = -r, r do
			local zz = z + dz
			if zz >= 0 and zz < Z then
				local step = (dz == -r or dz == r) and 1 or 2 * r
				for dx = -r, r, step do
					local xx = x + dx
					if xx >= 0 and xx < X then
						local k = zz * X + xx + 1
						if dem[k] > G.sea then sum = sum + chum[k]; n = n + 1 end
					end
				end
			end
		end
		if n > 0 then v = sum / n; break end
	end
	if G.chum_n > 200000 then G.chum_cache, G.chum_n = {}, 0 end
	G.chum_cache[i] = v
	G.chum_n = G.chum_n + 1
	return v
end

-- Biome heat (sea level) and humidity for an nx*nz area at x0,z0, x
-- fastest, bilinear between grid points.
function G.climate(x0, z0, nx, nz, HEAT, HUM)
	if not loaded then load() end
	local inv = 1 / blocksize
	local j = 0
	for z = z0, z0 + nz - 1 do
		local fz = (z + map_offset.z) * inv
		local iz = floor(fz)
		local tz = fz - iz
		if iz < 0 then iz, tz = 0, 0 elseif iz > Z - 2 then iz, tz = Z - 2, 1 end
		local r0, r1 = iz * X + 1, (iz + 1) * X + 1
		for x = x0, x0 + nx - 1 do
			local fx = (x + map_offset.x) * inv
			local ix = floor(fx)
			local tx = fx - ix
			if ix < 0 then ix, tx = 0, 0 elseif ix > X - 2 then ix, tx = X - 2, 1 end
			local a, b = cheat[r0 + ix], cheat[r0 + ix + 1]
			local c, d = cheat[r1 + ix], cheat[r1 + ix + 1]
			local h0 = a + (b - a) * tx
			j = j + 1
			HEAT[j] = h0 + (c + (d - c) * tx - h0) * tz - 50
			local hu = G.cell_humidity
			a, b = hu(r0 + ix), hu(r0 + ix + 1)
			c, d = hu(r1 + ix), hu(r1 + ix + 1)
			h0 = a + (b - a) * tx
			HUM[j] = h0 + (c + (d - c) * tx - h0) * tz
		end
	end
end

-- Rock province (see geology.lua): does this world have them?
function G.has_rock()
	if not loaded then load() end
	return crock ~= nil
end

-- Rock province byte of the cell at a world position. The position is
-- wobbled by up to ~11 nodes first, so province edges are irregular
-- instead of following the grid.
function G.rock_at(x, z)
	if not loaded then load() end
	if not crock then return 0 end
	local wx = x + 11 * msin(z * 0.043 + 2.1 * msin(x * 0.017))
	local wz = z + 11 * msin(x * 0.039 + 1.7 * msin(z * 0.021))
	local ix = floor((wx + map_offset.x) / blocksize)
	local iz = floor((wz + map_offset.z) / blocksize)
	if ix < 0 then ix = 0 elseif ix > X - 1 then ix = X - 1 end
	if iz < 0 then iz = 0 elseif iz > Z - 1 then iz = Z - 1 end
	return crock[iz * X + ix + 1]
end

-- Geology flags (GEO_*) of the grid cell at a world position.
function G.geo_at(x, z)
	if not loaded then load() end
	local ix = floor((x + map_offset.x) / blocksize)
	local iz = floor((z + map_offset.z) / blocksize)
	if ix < 0 then ix = 0 elseif ix > X - 1 then ix = X - 1 end
	if iz < 0 then iz = 0 elseif iz > Z - 1 then iz = Z - 1 end
	return geo[iz * X + ix + 1]
end

-- Marsh wetness (0..1) and delta fan share (0..1) for an nx*nz area at
-- x0,z0, x fastest, bilinear between grid points. Returns whether any of
-- it is wet or on a delta (false in worlds without the wetness map).
function G.wetness(x0, z0, nx, nz, OUT, DELTA)
	if not loaded then load() end
	if not cwet then return false end
	local inv = 1 / blocksize
	local j, any = 0, false
	for z = z0, z0 + nz - 1 do
		local fz = (z + map_offset.z) * inv - 0.5
		local iz = floor(fz)
		local tz = fz - iz
		if iz < 0 then iz, tz = 0, 0 elseif iz > Z - 2 then iz, tz = Z - 2, 1 end
		local r0, r1 = iz * X + 1, (iz + 1) * X + 1
		for x = x0, x0 + nx - 1 do
			local fx = (x + map_offset.x) * inv - 0.5
			local ix = floor(fx)
			local tx = fx - ix
			if ix < 0 then ix, tx = 0, 0 elseif ix > X - 2 then ix, tx = X - 2, 1 end
			local a, b = cwet[r0 + ix], cwet[r0 + ix + 1]
			local c, d = cwet[r1 + ix], cwet[r1 + ix + 1]
			-- (bit 128: delta fan; low 7 bits: wetness)
			local da, db, dc, dd = a >= 128 and 1 or 0, b >= 128 and 1 or 0,
				c >= 128 and 1 or 0, d >= 128 and 1 or 0
			a, b, c, d = a % 128, b % 128, c % 128, d % 128
			local h0 = a + (b - a) * tx
			local v = (h0 + (c + (d - c) * tx - h0) * tz) * (1 / 127)
			h0 = da + (db - da) * tx
			local dv = h0 + (dc + (dd - dc) * tx - h0) * tz
			j = j + 1
			OUT[j], DELTA[j] = v, dv
			if v > 0.05 or dv > 0.05 then any = true end
		end
	end
	return any
end

-- Grid cell -> world coordinates (cell corner, before offsets)
function G.cell_to_world(cx, cz)
	if not loaded then load() end
	return cx * blocksize - map_offset.x, cz * blocksize - map_offset.z
end

----------------------------------------------------------------------------
-- Polygons (from mapgen_rivers/polygons.lua)
----------------------------------------------------------------------------

local min_catchment = S.min_catchment / (blocksize * blocksize)
local wpower = S.river_widening_power
-- Width is tied to a fixed reference catchment, not to the threshold, so
-- lowering min_catchment adds small tributaries without widening rivers.
local ref_catchment = 3600 / (blocksize * blocksize)
local wfactor = 1 / (2 * blocksize * ref_catchment ^ wpower)
local min_width = 0.6 / blocksize -- half-width: streams are at least ~1 node wide
-- Diagonal (corner) channels are measured along the diagonal, so they need
-- a larger minimum to stay one node wide and connected edge to edge.
local min_corner = 0.9 / blocksize
local function river_width(flow)
	flow = abs(flow)
	if flow < min_catchment then return 0 end
	return min(max(wfactor * flow ^ wpower, min_width), 1)
end

-- Dry washes: in dry climates the rain-weighted flow stays below the river
-- threshold, yet storms still cut channels. A cell whose drainage area
-- (estimated as flow / local rain) is large enough gets a minimum-width
-- channel there; it is left dry later (see dry_streams).
local WASH_RAIN = 0.27
local wash_catchment = 2 * min_catchment
local function channel_width(i)
	local f = abs(rivers[i])
	if f >= min_catchment then return river_width(f) end
	if crain then
		local r = crain[i] * (1 / 50)
		if r < WASH_RAIN and f >= wash_catchment * max(r, 0.08) then return min_width end
	end
	return 0
end

local bounds = {}
local function make_polygons(minp, maxp, polygons)
	local chulens = maxp.x - minp.x + 1
	local xpmin = max(floor((minp.x + map_offset.x) / blocksize - 0.5), 0)
	local xpmax = min(ceil((maxp.x + map_offset.x) / blocksize + 0.5), X - 2)
	local zpmin = max(floor((minp.z + map_offset.z) / blocksize - 0.5), 0)
	local zpmax = min(ceil((maxp.z + map_offset.z) / blocksize + 0.5), Z - 2)

	for xp = xpmin, xpmax do
		for zp = zpmin, zpmax do
			local iA, iB = index(xp, zp), index(xp + 1, zp)
			local iC, iD = index(xp + 1, zp + 1), index(xp, zp + 1)
			local poly_x = {
				(offset_x[iA] + xp) * blocksize - map_offset.x,
				(offset_x[iB] + xp + 1) * blocksize - map_offset.x,
				(offset_x[iC] + xp + 1) * blocksize - map_offset.x,
				(offset_x[iD] + xp) * blocksize - map_offset.x,
			}
			local poly_z = {
				(offset_z[iA] + zp) * blocksize - map_offset.z,
				(offset_z[iB] + zp) * blocksize - map_offset.z,
				(offset_z[iC] + zp + 1) * blocksize - map_offset.z,
				(offset_z[iD] + zp + 1) * blocksize - map_offset.z,
			}
			local zmin = max(floor(min(poly_z[1], poly_z[2], poly_z[3], poly_z[4])) + 1, minp.z)
			local zmax = min(floor(max(poly_z[1], poly_z[2], poly_z[3], poly_z[4])), maxp.z)
			if zmin <= zmax then
				local polygon = {x = poly_x, z = poly_z, i = {iA, iB, iC, iD}}
				local any = false
				for z = zmin, zmax do bounds[z] = bounds[z] or {}; local b = bounds[z]; for k = #b, 1, -1 do b[k] = nil end end
				local i1 = 4
				for i2 = 1, 4 do
					local z1, z2 = poly_z[i1], poly_z[i2]
					local lzmin = floor(min(z1, z2)) + 1
					local lzmax = floor(max(z1, z2))
					if lzmin <= lzmax then
						local x1, x2 = poly_x[i1], poly_x[i2]
						local a = (x1 - x2) / (z1 - z2)
						local b = x1 - a * z1
						for z = max(lzmin, minp.z), min(lzmax, maxp.z) do
							local bz = bounds[z]
							bz[#bz + 1] = a * z + b
						end
					end
					i1 = i2
				end
				for z = zmin, zmax do
					local zlist = bounds[z]
					table.sort(zlist)
					for l = 1, floor(#zlist / 2) do
						local xmin = max(floor(zlist[l * 2 - 1]) + 1, minp.x)
						local xmax = min(floor(zlist[l * 2]), maxp.x)
						local i = (z - minp.z) * chulens + (xmin - minp.x) + 1
						for _ = xmin, xmax do
							polygons[i] = polygon
							any = true
							i = i + 1
						end
					end
				end
				if any then
					polygon.dem = {dem[iA], dem[iB], dem[iC], dem[iD]}
					polygon.lake = {lakes[iA], lakes[iB], lakes[iC], lakes[iD]}
					polygon.geo = geo[iA]
					local rA, rB = channel_width(iA), channel_width(iB)
					local rC, rD = channel_width(iC), channel_width(iD)
					local function cw(r) return r > 0 and max(r, min_corner) or 0 end
					polygon.river_corners = {cw(rA), 1 - cw(rB), 2 - cw(rC), 1 - cw(rD)}
					polygon.rw = max(rA, rB, rC, rD) * blocksize -- widest half-width, nodes
					if ccan then
						local a, b, c, d = ccan[iA], ccan[iB], ccan[iC], ccan[iD]
						if a + b + c + d > 0 then
							polygon.can = {a, b, c, d}
							polygon.rivc = {rA > 0, rB > 0, rC > 0, rD > 0}
						end
					end
					local dA, dB, dC, dD = dirs[iA], dirs[iB], dirs[iC], dirs[iD]
					if cwup then
						local wA, wB, wC, wD = cwup[iA], cwup[iB], cwup[iC], cwup[iD]
						-- an edge carries the water of the corner it flows from
						polygon.wue = {
							max(dA == 1 and wA or 0, dD == 3 and wD or 0),
							max(dA == 2 and wA or 0, dB == 4 and wB or 0),
							max(dB == 1 and wB or 0, dC == 3 and wC or 0),
							max(dD == 2 and wD or 0, dC == 4 and wC or 0),
							wA, wB, wC, wD,
						}
					end
					polygon.rivers = {
						(dA == 1 and rA or 0) + (dD == 3 and rD or 0),
						(dA == 2 and rA or 0) + (dB == 4 and rB or 0),
						1 - (dB == 1 and rB or 0) - (dC == 3 and rC or 0),
						1 - (dD == 2 and rD or 0) - (dC == 4 and rC or 0),
					}
				end
			end
		end
	end
end

----------------------------------------------------------------------------
-- Heightmaps (from mapgen_rivers/heightmap.lua, original algorithm)
----------------------------------------------------------------------------

local riverbed_slope = S.riverbed_slope * blocksize
local OCEAN_FLOOR = S.sea_level - 60

local function interp(v00, v01, v11, v10, xf, zf)
	local v0 = v01 * xf + v00 * (1 - xf)
	local v1 = v11 * xf + v10 * (1 - xf)
	return v1 * zf + v0 * (1 - zf)
end

local polys = {}
local df = {}
-- Fills terrain/lake/geo arrays for integer area minp..maxp (2D, x fastest).
-- rh (optional): distance in nodes to the nearest river bank (0 in rivers).
local function heightmaps(minp, maxp, th, lh, gh, rh, rwh, cdh, wuh)
	local n = (maxp.x - minp.x + 1) * (maxp.z - minp.z + 1)
	for i = 1, n do polys[i] = false end
	make_polygons(minp, maxp, polys)
	local sea = S.sea_level
	local i = 1
	for z = minp.z, maxp.z do
		for x = minp.x, maxp.x do
			local poly = polys[i]
			if poly then
				local xf, zf = transform_quadri(poly.x, poly.z, x, z)
				local r = poly.rivers
				local c = poly.river_corners
				local r_west, r_north, r_east, r_south = r[1], r[2], r[3], r[4]
				local c_NW, c_NE, c_SE, c_SW = c[1], c[2], c[3], c[4]
				df[1], df[2], df[3], df[4] = r_west - xf, r_north - zf, xf - r_east, zf - r_south
				df[5], df[6], df[7], df[8] = c_NW - xf - zf, xf - zf - c_NE, xf + zf - c_SE, zf - xf - c_SW
				local dmax, imax = 0, 0
				for j = 1, 8 do
					if df[j] >= dmax then dmax, imax = df[j], j end
				end
				if rh then
					local rd = 1e9
					local sel = 0
					if imax > 0 and dmax > 0 then
						rd = 0
						sel = imax
					else
						-- bank distances (polygon units) to edges/corners with a river
						local d
						if r_west > 0 then d = xf - r_west; if d < rd then rd, sel = d, 1 end end
						if r_north > 0 then d = zf - r_north; if d < rd then rd, sel = d, 2 end end
						if r_east < 1 then d = r_east - xf; if d < rd then rd, sel = d, 3 end end
						if r_south < 1 then d = r_south - zf; if d < rd then rd, sel = d, 4 end end
						if c_NW > 0 then d = (xf + zf - c_NW) * 0.7; if d < rd then rd, sel = d, 5 end end
						if c_NE < 1 then d = (c_NE - xf + zf) * 0.7; if d < rd then rd, sel = d, 6 end end
						if c_SE < 2 then d = (c_SE - xf - zf) * 0.7; if d < rd then rd, sel = d, 7 end end
						if c_SW < 1 then d = (c_SW - zf + xf) * 0.7; if d < rd then rd, sel = d, 8 end end
						rd = max(rd, 0) * blocksize
					end
					local wue = poly.wue
					wuh[i] = (wue and sel > 0) and wue[sel] or -1
					rh[i] = rd
					rwh[i] = poly.rw
					cdh[i] = 0
				end
				-- Keep river surfaces level across their width.
				if imax == 0 then
					local x0 = max(r_west, c_NW - zf, zf - c_SW)
					local x1 = min(r_east, c_NE + zf, c_SE - zf)
					local z0 = max(r_north, c_NW - xf, xf - c_NE)
					local z1 = min(r_south, c_SW + xf, c_SE - xf)
					if x1 > x0 and z1 > z0 then
						xf = (xf - x0) / (x1 - x0)
						zf = (zf - z0) / (z1 - z0)
					end
				elseif imax == 1 then xf = 0
				elseif imax == 2 then zf = 0
				elseif imax == 3 then xf = 1
				elseif imax == 4 then zf = 1
				elseif imax == 5 then xf, zf = 0, 0
				elseif imax == 6 then xf, zf = 1, 0
				elseif imax == 7 then xf, zf = 1, 1
				elseif imax == 8 then xf, zf = 0, 1
				end
				local v = poly.dem
				local terrain = floor(0.5 + interp(v[1], v[2], v[3], v[4], xf, zf))
				local slope_x = zf * (v[3] - v[4]) + (1 - zf) * (v[2] - v[1]) < 0
				local slope_z = xf * (v[3] - v[2]) + (1 - xf) * (v[4] - v[1]) < 0
				local lake_id
				if slope_x then lake_id = slope_z and 3 or 2 else lake_id = slope_z and 4 or 1 end
				-- Water from the chosen corner only if it holds a lake there. A
				-- dry corner's lake level is its own ground height, which on a
				-- twisted cell (a spike at that corner) can stand above the
				-- terrain here and would leave water standing on the slope.
				local pl = poly.lake[lake_id]
				local lake = pl > poly.dem[lake_id] and max(floor(pl), terrain) or terrain
				local cv = poly.can
				if cv and rh then
					-- canyon depth here: linear between corners, but a step
					-- (the waterfall) where it jumps between two corners
					-- Only the corners on the river carry a canyon depth.
					local rc = poly.rivc
					local cmax, cmin = -1, 1e9
					for k = 1, 4 do
						if rc[k] then
							if cv[k] > cmax then cmax = cv[k] end
							if cv[k] < cmin then cmin = cv[k] end
						end
					end
					local cd = 0
					if cmax >= 0 then
						-- corner positions: 1 (0,0) 2 (1,0) 3 (1,1) 4 (0,1)
						local w1, w2 = (1 - xf) * (1 - zf), xf * (1 - zf)
						local w3, w4 = xf * zf, (1 - xf) * zf
						if cmax - cmin > 6 then
							-- the head of the canyon: nearest river corner
							local bw = -1
							if rc[1] and w1 > bw then bw, cd = w1, cv[1] end
							if rc[2] and w2 > bw then bw, cd = w2, cv[2] end
							if rc[3] and w3 > bw then bw, cd = w3, cv[3] end
							if rc[4] and w4 > bw then bw, cd = w4, cv[4] end
						else
							local sw, sc = 0, 0
							if rc[1] then sw, sc = sw + w1, sc + w1 * cv[1] end
							if rc[2] then sw, sc = sw + w2, sc + w2 * cv[2] end
							if rc[3] then sw, sc = sw + w3, sc + w3 * cv[3] end
							if rc[4] then sw, sc = sw + w4, sc + w4 * cv[4] end
							cd = sw > 0 and sc / sw or cmax
						end
					end
					if cd > 1 then
						-- canyon floor: blended between the river corners'
						-- floors (river level minus depth), so it falls
						-- steadily downstream; a step at the head
						local pl, pd = poly.lake, poly.dem
						local w1, w2 = (1 - xf) * (1 - zf), xf * (1 - zf)
						local w3, w4 = xf * zf, (1 - xf) * zf
						local ws = {w1, w2, w3, w4}
						local Ff
						if cmax - cmin > 6 then
							local bw = -1
							for k = 1, 4 do
								if rc[k] and ws[k] > bw then bw, Ff = ws[k], max(pl[k], pd[k]) - cv[k] end
							end
						else
							local sw, sf = 0, 0
							for k = 1, 4 do
								if rc[k] then
									sw = sw + ws[k]; sf = sf + ws[k] * (max(pl[k], pd[k]) - cv[k])
								end
							end
							Ff = sf / sw
						end
						local F = floor(Ff)
						if imax > 0 and dmax > 0 then
							lake = min(lake, F)
							if rh then cdh[i] = cd end
						end
					end
				end
				if imax > 0 and dmax > 0 then
					terrain = min(max(lake, sea) - floor(1 + dmax * riverbed_slope), terrain)
				end
				th[i], lh[i], gh[i] = terrain, lake, poly.geo
			else
				th[i], lh[i], gh[i] = OCEAN_FLOOR, OCEAN_FLOOR, 0
				if rh then rh[i] = 1e9; rwh[i] = 0; cdh[i] = 0; wuh[i] = -1 end
			end
			i = i + 1
		end
	end
end

----------------------------------------------------------------------------
-- Column interface (same as geoform's terrain module)
----------------------------------------------------------------------------

local DISTORT = S.distort * blocksize
local warp_maps = {}
local wbx, wbz = {}, {}
local th, lh, gh, rh, rwh, cdh, wuh = {}, {}, {}, {}, {}, {}, {}
local EWU = {} -- per column: wettest humidity upstream of the nearest river (-1: unknown)
G.GEO, G.LAVA, G.RD, G.RW = {}, {}, {}, {}

local function smoothstep(a, b, x)
	local t = (x - a) / (b - a)
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	return t * t * (3 - 2 * t)
end

-- Height at a single point, cached (used for volcano crater levels).
local point_cache = {}
local p_th, p_lh, p_gh = {}, {}, {}
local function height_at(x, z)
	local key = x * 65536 + z
	local h = point_cache[key]
	if h then return h end
	local p = {x = x, z = z}
	heightmaps(p, p, p_th, p_lh, p_gh)
	h = p_th[1]
	point_cache[key] = h
	return h
end

local GEO_FLOW = 16
-- Lava-flow tongues on active volcanoes (dark rock, or obsidian in games
-- without basalt). Off by default.
local LAVA_FLOWS = CONF.get_bool("lava_flows", false)
local log_craters = CONF.get_bool("log_craters", false)
G.GEO_FLOW = GEO_FLOW
local bor = bit.bor
local atan2, sin, cos, pi, exp = math.atan2, math.sin, math.cos, math.pi, math.exp

-- Deterministic per-volcano random numbers.
local function hrand(v, k)
	local n = (v.x * 73856093 + v.z * 19349663 + k * 83492791) % 2147483647
	n = (n * 48271) % 2147483647
	n = (n * 48271) % 2147483647
	return n / 2147483647
end

local active_volcanoes
local function volcanoes()
	if active_volcanoes then return active_volcanoes end
	active_volcanoes = {}
	-- Biome heat lost per node of height, as the mapgen has it. Below heat
	-- 35 at the summit the snowy biomes take the upper flanks (Minetest
	-- Game: icesheet, tundra, snowy grassland and taiga are 0-25, the
	-- nearest snow-free one 45), and lava creeks would run over snow and ice.
	local chill = (S.alpine_snow and (tonumber(CONF.get("alpine_chill")) or 0.24)
		or (tonumber(CONF.get("altitude_chill")) or 0.06)) / S.vscale
	local function icy(v, vo)
		if not cheat then return false end
		local peak = height_at(vo.x, vo.z)
		local heat = cheat[index(v.x, v.y)] - 50 - max(peak - G.sea - 20, 0) * chill
		return heat < 35
	end
	for _, v in ipairs(meta.volcanoes or {}) do
		if v.active then
			local wx, wz = G.cell_to_world(v.x, v.y)
			local R = v.r * blocksize
			local vo = {x = floor(wx), z = floor(wz), R = R, h = v.h, shield = v.shield}
			local r = function(k) return hrand(vo, k) end
			if vo.shield then
				-- broad caldera, lava lake, many long flows, shallow gullies
				vo.rc = 22 + R * 0.06
				vo.depth = 8 + v.h * 0.05
				vo.crater = r(1) < 0.75 and "lava" or "dry"
				vo.gully = v.h * 0.02
				vo.nflows = 5 + floor(r(2) * 4)
				vo.cap = 0
			else
				vo.rc = 12 + R * 0.035
				vo.depth = 10 + v.h * 0.08
				local c = r(1)
				vo.crater = c < 0.45 and "lava" or c < 0.75 and "lake" or "dry"
				vo.gully = v.h * 0.07
				vo.nflows = 1 + floor(r(2) * 3)
				vo.cap = 0.24
			end
			if not LAVA_FLOWS then vo.nflows = 0 end
			vo.ngully = max(8, floor(R / 40))
			vo.seed = (vo.x * 92821 + vo.z * 68917) % 4294967296
			-- some volcanoes run lava down their creek beds instead of water
			-- (not where the upper flanks are under snow and ice)
			vo.lava_creeks = S.lava_creeks and r(20) < 0.35 and not icy(v, vo) or nil
			if vo.lava_creeks then
				-- lakes and sea near the creeks (grid cells, so every chunk
				-- agrees): lava keeps well away from them
				local wet, nw = {}, 0
				local rr = math.ceil((R * 0.6 + 24) / blocksize) + 4
				for cz = max(v.y - rr, 0), min(v.y + rr, Z - 1) do
					for cx = max(v.x - rr, 0), min(v.x + rr, X - 1) do
						if (cx - v.x) ^ 2 + (cz - v.y) ^ 2 <= rr * rr then
							local ci = index(cx, cz)
							if lakes[ci] > dem[ci] + 0.5 or dem[ci] < G.sea + 3 then
								local wx2, wz2 = G.cell_to_world(cx, cz)
								wet[nw + 1], wet[nw + 2] = wx2, wz2
								nw = nw + 2
							end
						end
					end
				end
				vo.wet = wet
			end
			vo.ph = {}
			for k = 1, 6 do vo.ph[k] = r(10 + k) * 2 * pi end
			vo.flows = {}
			for k = 1, vo.nflows do
				vo.flows[k] = {
					a = r(20 + k) * 2 * pi,
					len = R * (0.45 + 0.6 * r(30 + k)),
					w = 4 + 7 * r(40 + k),
					wig = 0.2 + 0.3 * r(60 + k),
					ph = r(50 + k) * 2 * pi,
				}
			end
			vo.ext = R * 1.15
			active_volcanoes[#active_volcanoes + 1] = vo
		end
	end
	return active_volcanoes
end

-- Node-level detail on active volcanoes: radial gullies, lava flow tongues,
-- an ash cap, and an irregular crater with a raised rim holding lava, a
-- crater lake or nothing.
local PI_INV = 1 / math.pi
-- Per-gully random in [0,1) from the volcano and gully index.
local function ghash(seed, m, k)
	local n = (seed + m * 2654435761 + k * 40503) % 4294967296
	n = (n * 1103515245 + 12345) % 2147483648
	n = (n * 1103515245 + 12345) % 2147483648
	return n / 2147483648
end

local crater_levels -- defined after G.generate_columns' helpers
local join_streams -- defined further down

-- dry: shape only (no liquid), used to find where the crater would spill.
local function shape_volcano(v, x0, z0, nx, nz, H, WS, GEO, LAVA, RD, sea, dry)
	local peak = height_at(v.x, v.z)
	if peak < sea + 15 then return end
	if not dry then crater_levels(v, sea) end
	local ph = v.ph
	local rc, depth = v.rc, v.depth
	local rimh = depth * 0.35
	local floor_y = peak - depth * 0.65
	-- Liquid levels, already lowered to where the real rim would let the
	-- crater overflow (false = it would drain: no liquid).
	local lava_y, lake_y = v.lava_level, v.lake_level
	local basin = not dry and v.basin
	local bx0, bz0, bnx = v.bx0, v.bz0, v.bnx
	local R, ext = v.R, v.ext
	local NG = v.ngully
	local gA = v.gully
	local flows, nflows = v.flows, v.nflows
	local cap = v.cap
	local crater = v.crater
	local j = 0
	for z = z0, z0 + nz - 1 do
		local dz = z - v.z
		for x = x0, x0 + nx - 1 do
			j = j + 1
			local dx = x - v.x
			local d = sqrt(dx * dx + dz * dz)
			if d < ext then
				local h = H[j]
				-- Columns that were dry stay dry when carved (the grid's
				-- water level belongs to the uncarved surface).
				if WS[j] <= h then WS[j] = -1e9 end
				local th = atan2(dz, dx)
				local q = d / R
				local g = GEO[j]
				-- irregular crater radius
				local rce = rc * (1 + 0.13 * sin(3 * th + ph[1]) + 0.06 * sin(7 * th + ph[2]))
				local qc = d / rce
				-- Gullies: V-shaped ravines on the flanks. Each one has its
				-- own depth, width and reach (some are missing), so they are
				-- irregular; they fade out near mapped rivers, so they end as
				-- tributaries instead of cutting across a river.
				if gA > 0 and qc > 1.3 then
					local rfade = smoothstep(3, 16, RD[j])
					if rfade > 0 then
						local wob = 0.9 * sin(d * 0.021 + th * 5 + ph[3]) +
							0.5 * sin(d * 0.047 + th * 11 + ph[4]) + 0.6 * sin(th * 4 + ph[2])
						local u = th * NG + wob
						local m = floor(u * PI_INV + 0.5) % (2 * NG) -- continuous across the -pi/pi seam
						local seed = v.seed
						local depth_k = ghash(seed, m, 1)
						if depth_k > 0.2 then
							local s = sin(u)
							local t = 1 - abs(s)
							-- width: exponent 3..10 (lower = wider ravine)
							t = t ^ (3 + 7 * ghash(seed, m, 2))
							local reach = 0.45 + 0.45 * ghash(seed, m, 3)
							local top = 0.05 + 0.15 * ghash(seed, m, 4)
							local amp = gA * (0.3 + 0.9 * depth_k) *
								smoothstep(top, top + 0.12, q) *
								(1 - smoothstep(reach * 0.6, reach, q))
							h = h - amp * t * rfade
						end
					end
				end
				-- lava flows: raised tongues spreading downhill from the vent
				if d > rce * 0.9 then
					for k = 1, nflows do
						local f = flows[k]
						if d < f.len then
							-- meander as a sideways offset in nodes (bounded), not an angle
							local side = f.wig * 90 * sin(d * 0.011 + f.ph) * min(1, d / 200) +
								8 * sin(d * 0.037 + 2 * f.ph)
							local da = th - f.a - side / d
							da = (da + pi) % (2 * pi) - pi
							local lat = abs(da) * d
							-- narrow near the vent, spreading into a lobe downhill
							local w = f.w * (0.6 + 2 * (d / f.len) ^ 2)
							if lat < w then
								local e = lat / w
								local thick = (2 + 0.004 * f.len) * (1 - e * e) *
									(1 - smoothstep(0.8 * f.len, f.len, d))
								h = h + thick
								g = bor(g, GEO_FLOW)
							end
						end
					end
				end
				-- ash and scoria cap near the summit (ragged edge)
				if cap > 0 and q < cap * (1 + 0.25 * sin(5 * th + ph[5]) + 0.12 * sin(13 * th + ph[6])) then
					g = bor(g, 2)
				end
				-- crater with a raised rim
				if qc < 2.2 then
					local r1 = (qc - 1) / 0.45
					h = h + rimh * exp(-r1 * r1)
					if qc < 1 then
						local bowl = floor_y + (peak + rimh - floor_y) * qc ^ 2.2
						if h > bowl then h = bowl end
						g = 3
						WS[j] = -1e9
					end
				end
				-- Crater liquid fills exactly the basin that holds it.
				if basin then
					local bxi, bzi = x - bx0, z - bz0
					if bxi >= 0 and bzi >= 0 and bxi < bnx and bzi < bnx
							and basin[bzi * bnx + bxi + 1] then
						if lava_y then
							LAVA[j] = lava_y
							WS[j] = -1e9
						else
							WS[j] = lake_y
						end
					end
				end
				H[j] = floor(h + 0.5)
				GEO[j] = g
			end
		end
	end
end

-- Lava creeks: on some volcanoes the creeks on the upper flanks run with
-- lava instead of water. Where a lava creek ends, the cooled lava has
-- built a dam (the flow's toe) higher than the lava, so it pools there and
-- does not run on down the bed (flowing liquid that falls renews itself);
-- below that the bed is dry for a stretch (LC_GAP nodes) and then the
-- water comes back, so lava never meets water. Not inside the crater,
-- which has its own liquid.
local LC_GAP = 24
local LCG = {} -- (columns of the dry stretch)
local function lava_creeks(v, x0, z0, nx, nz, H, WS, LAVA)
	if v.lake_level then return end -- (a crater lake would meet the lava)
	-- (and none near lakes or the sea: v.wet)
	local R = v.R
	local r1 = R * 0.6
	local rin = v.rc * 1.5
	local wet = v.wet
	local keepw2 = (2.5 * blocksize) ^ 2         -- water kept this near
	local keep2 = (2.5 * blocksize + LC_GAP) ^ 2 -- lava only beyond this
	local j, ng = 0, 0
	for z = z0, z0 + nz - 1 do
		local dz = z - v.z
		for x = x0, x0 + nx - 1 do
			j = j + 1
			local dx = x - v.x
			local d2 = dx * dx + dz * dz
			if d2 < (r1 + LC_GAP) ^ 2 and d2 > rin * rin then
				local w = WS[j]
				if w > H[j] then
					-- distance to the nearest lake or sea cell: near it the
					-- water stays; further out a dry stretch; then lava
					local dw = 1e18
					for k = 1, #wet, 2 do
						local ex, ez = x - wet[k], z - wet[k + 1]
						local e2 = ex * ex + ez * ez
						if e2 < dw then dw = e2 end
					end
					if dw >= keepw2 then
						if d2 < r1 * r1 and dw >= keep2 then
							local l = floor(w)
							if not LAVA[j] or LAVA[j] < l then LAVA[j] = l end
						else
							ng = ng + 1; LCG[ng] = j
						end
						WS[j] = -1e9
					end
				end
			end
		end
	end
	-- the dam: dry-stretch columns near the lava rise above it
	for k = 1, ng do
		local c = LCG[k]
		local cx = (c - 1) % nx
		local cz = (c - 1 - cx) / nx
		local top = -1e9
		for oz = max(cz - 2, 0), min(cz + 2, nz - 1) do
			for ox = max(cx - 2, 0), min(cx + 2, nx - 1) do
				local l = LAVA[oz * nx + ox + 1]
				if l and l > top then top = l end
			end
		end
		if top > -1e9 and H[c] < top + 1 then H[c] = top + 1 end
	end
end

-- Terrain, lake levels, geology and river distance before volcano detail.
local function base_columns(x0, z0, nx, nz, H, WS, GEO, RD, RW, CD)
	local n = nx * nz
	if DISTORT > 0 then
		-- Horizontal distortion (2D; mapgen_rivers used 3D): breaks up the
		-- straight polygon edges. Sample the heightmap on the integer
		-- bounding box of the distorted positions, interpolate.
		local key = nx * 65536 + nz
		local wm = warp_maps[key]
		if not wm then
			local size = {x = nx, y = nz, z = 1}
			local np = {offset = 0, scale = 1, spread = {x = 64, y = 64, z = 64},
				octaves = 3, persistence = 0.5, lacunarity = 2, flags = "eased"}
			np.seed = 1789
			local a = ValueNoiseMap(np, size)
			np.seed = 1790
			wm = {a, ValueNoiseMap(np, size)}
			warp_maps[key] = wm
		end
		local p0 = {x = x0, y = z0}
		wm[1]:get_2d_map_flat(p0, wbx)
		wm[2]:get_2d_map_flat(p0, wbz)
		local xmin, xmax, zmin, zmax = 1e9, -1e9, 1e9, -1e9
		local i = 0
		for z = z0, z0 + nz - 1 do
			for x = x0, x0 + nx - 1 do
				i = i + 1
				local xv, zv = x + wbx[i] * DISTORT, z + wbz[i] * DISTORT
				wbx[i], wbz[i] = xv, zv
				if xv < xmin then xmin = xv end
				if xv > xmax then xmax = xv end
				if zv < zmin then zmin = zv end
				if zv > zmax then zmax = zv end
			end
		end
		local pmin = {x = floor(xmin), z = floor(zmin)}
		local pmax = {x = floor(xmax) + 1, z = floor(zmax) + 1}
		heightmaps(pmin, pmax, th, lh, gh, rh, rwh, cdh, wuh)
		local incr = pmax.x - pmin.x + 1
		for j = 1, n do
			local xn, zn = wbx[j], wbz[j]
			local xi, zi = floor(xn), floor(zn)
			local i0 = (zi - pmin.z) * incr + (xi - pmin.x) + 1
			local i1, i3 = i0 + 1, i0 + incr
			local i2 = i3 + 1
			local xf, zf = xn - xi, zn - zi
			local t0 = th[i0] + (th[i1] - th[i0]) * xf
			local t1 = th[i3] + (th[i2] - th[i3]) * xf
			local hv = t0 + (t1 - t0) * zf
			-- Narrow channels: interpolation would fill a 1-node channel
			-- halfway and break it up. A column close enough to a channel
			-- sample takes that sample's bed, so channels stay connected.
			local rbi, bd = nil, 0.62
			if rh[i0] == 0 then local d = xf * xf + zf * zf; if d < bd then bd, rbi = d, i0 end end
			if rh[i1] == 0 then local d = (1 - xf) ^ 2 + zf * zf; if d < bd then bd, rbi = d, i1 end end
			if rh[i3] == 0 then local d = xf * xf + (1 - zf) ^ 2; if d < bd then bd, rbi = d, i3 end end
			if rh[i2] == 0 then local d = (1 - xf) ^ 2 + (1 - zf) ^ 2; if d < bd then bd, rbi = d, i2 end end
			if rbi then
				-- the channel's own bed and water level (a neighbouring
				-- sample may belong to the next, lower river reach)
				local rb = th[rbi]
				if rb < hv then hv = rb end
				WS[j] = lh[rbi]
				if CD then CD[j] = cdh[rbi] end
			else
				if CD then CD[j] = 0 end
				WS[j] = min(lh[i0], lh[i1], lh[i2], lh[i3])
			end
			H[j] = floor(hv + 0.5)
			GEO[j] = gh[i0]
			RD[j] = min(rh[i0], rh[i1], rh[i2], rh[i3])
			if CD then
				local bi, br = i0, rh[i0]
				if rh[i1] < br then bi, br = i1, rh[i1] end
				if rh[i2] < br then bi, br = i2, rh[i2] end
				if rh[i3] < br then bi, br = i3, rh[i3] end
				EWU[j] = rbi and wuh[rbi] or wuh[bi]
			end
			RW[j] = max(rwh[i0], rwh[i1], rwh[i2], rwh[i3])
		end
	else
		heightmaps({x = x0, z = z0}, {x = x0 + nx - 1, z = z0 + nz - 1}, th, lh, gh, rh, rwh, cdh, wuh)
		for j = 1, n do
			H[j], WS[j], GEO[j], RD[j], RW[j] = th[j], lh[j], gh[j], rh[j], rwh[j]
			if CD then CD[j] = cdh[j]; EWU[j] = wuh[j] end
		end
	end
end

-- Binary min-heap of (key, value) in two parallel arrays.
local function heap_push(K, V, n, k, v)
	n = n + 1
	local i = n
	while i > 1 do
		local p = floor(i / 2)
		if K[p] <= k then break end
		K[i], V[i] = K[p], V[p]
		i = p
	end
	K[i], V[i] = k, v
	return n
end
local function heap_pop(K, V, n)
	local k, v = K[1], V[1]
	local lk, lv = K[n], V[n]
	n = n - 1
	local i = 1
	while true do
		local c = 2 * i
		if c > n then break end
		if c < n and K[c + 1] < K[c] then c = c + 1 end
		if K[c] >= lk then break end
		K[i], V[i] = K[c], V[c]
		i = c
	end
	if n > 0 then K[i], V[i] = lk, lv end
	return k, v, n
end

-- Where would this crater overflow? Build the crater area as the mapgen
-- will (terrain + volcano shape, no liquid), then flood from the vent in
-- order of height: the level at which the flood first reaches the edge of
-- the area is the lowest gap in the rim. Liquids are kept below it, and
-- left out when that would make them too shallow. Done once per volcano.
crater_levels = function(v, sea)
	if v.levels_done then return end
	v.levels_done = true
	v.lava_level, v.lake_level = false, false
	if v.crater == "dry" then return end
	local Rp = ceil(v.rc * 1.2 * 2.2) + 2
	local x0, z0, nx = v.x - Rp, v.z - Rp, 2 * Rp + 1
	local n = nx * nx
	local PH, PW, PG, PR, PL, PRW = {}, {}, {}, {}, {}, {}
	base_columns(x0, z0, nx, nx, PH, PW, PG, PR, PRW)
	join_streams(nx, nx, PH, PW, PR)
	shape_volcano(v, x0, z0, nx, nx, PH, PW, PG, PL, PR, sea, true)
	local K, V, hn = {}, {}, 0
	local seen = {}
	local c = Rp * nx + Rp + 1
	seen[c] = true
	hn = heap_push(K, V, hn, PH[c], c)
	local spill
	while hn > 0 do
		local lvl, i
		lvl, i, hn = heap_pop(K, V, hn)
		local zi = floor((i - 1) / nx)
		local xi = i - 1 - zi * nx
		if xi == 0 or zi == 0 or xi == nx - 1 or zi == nx - 1 then
			spill = lvl
			break
		end
		-- liquids spread to the 4 side neighbours only
		for _, o in ipairs({i - 1, i + 1, i - nx, i + nx}) do
			if not seen[o] then
				seen[o] = true
				local h = PH[o]
				hn = heap_push(K, V, hn, h > lvl and h or lvl, o)
			end
		end
	end
	if not spill then return end
	local peak = height_at(v.x, v.z)
	local floor_y = floor(peak - v.depth * 0.65 + 0.5)
	-- surface one node below the lowest point of the rim
	local top = spill - 1
	if v.crater == "lava" then
		local l = min(floor(floor_y + 2), top)
		if l >= floor_y + 1 then v.lava_level = l end
	else
		local l = min(floor(floor_y + v.depth * 0.55), top)
		if l >= floor_y + 2 then v.lake_level = l end
	end
	-- The basin: columns joined to the vent below the liquid surface.
	local L = v.lava_level or v.lake_level
	if L then
		local basin, st = {}, {c}
		basin[c] = true
		while #st > 0 do
			local i = st[#st]
			st[#st] = nil
			for _, o in ipairs({i - 1, i + 1, i - nx, i + nx}) do
				if not basin[o] and PH[o] and PH[o] < L then
					basin[o] = true
					st[#st + 1] = o
				end
			end
		end
		v.basin, v.bx0, v.bz0, v.bnx = basin, x0, z0, nx
	end
	if log_craters then
		core.log("action", ("[geoform] crater at %d,%d (%s): floor %d, rim gap %d, level %s")
			:format(v.x, v.z, v.crater, floor_y, spill,
				tostring(v.lava_level or v.lake_level)))
	end
end

-- Streams in dry climates. Small streams carry water only after rare
-- storms, so they are dry washes. Where a dry stream crosses an upland,
-- flash floods have cut it into a slot canyon: 2-6 nodes wide, 8-40 deep,
-- winding with the stream. Large rivers fed from wetter land keep water.
-- Winding slots (worlds made since): the slot snakes from side to side of
-- the stream's course in tight bends, pinches to a node or two and opens
-- into wider chambers, and its walls are undercut by the mapgen (narrow
-- at the rim, wider below: GEO_SLOT marks the slot floor columns).
local SLOTS = CONF.get_bool("slot_canyons", true)
-- Share of dry streams that become slot canyons (0..1).
local SLOT_SHARE = tonumber(CONF.get("slot_canyon_share")) or 0.5
-- Streams up to this half-width (nodes) dry up in dry climates.
local DRY_MAXW = 3
local slot_maps = {}
G.GEO_SLOT = 512     -- floor of a winding slot, deep enough to undercut its walls
G.GEO_SLOT_CUT = 1024 -- any column a winding slot cut down
-- (per column: sideways shift of the slot's course, and its width)
slot_maps.WX, slot_maps.WZ, slot_maps.WW, slot_maps.BX, slot_maps.BZ = {}, {}, {}, {}, {}
local SN, SD, SHT, SHU, SL, SL2 = {}, {}, {}, {}, {}, {}

-- Irregular lake shores. Near a lake (not the sea), the shore is warped
-- sideways by smooth noise (bays and points tens of nodes across: the
-- ground is taken from up to ~16 columns away, fading out away from the
-- shore, near rivers and near other water), then roughened a little up and
-- down. Water follows: below the lake level is lake, above is dry.
local LAKE_SHORES = CONF.get_bool("lake_shores", true)
-- noise maps by area size; also .sws (water level before the warp) and
-- .smod (columns the warp changed)
local shore_maps = {sws = {}, smod = {}}
local SHX, SHZ, SHN, SHN2 = {}, {}, {}, {}
local LLV, LLV2, SHH, SDS, OTH, OTH2 = {}, {}, {}, {}, {}, {}
local SHORE_BAND = 26
local SHORE_WARP = 16
local function lake_shores(x0, z0, nx, nz, H, WS, RD, sea)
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


-- Streams always drain: water that would pool with no lower way out (a
-- confluence where a tributary's level lies across the main channel, a
-- bump left by rounding) is let out by lowering the water that blocks it,
-- never by raising anything (so nothing can spill). Ways out: lakes, the
-- sea and the edge of the work area.
local DSL, DFL, DLV, DBK = {}, {}, {}, {}
local FLAT_RIVERS = S.flat_rivers -- (off in worlds made before it existed)
local function drain_streams(nx, nz, H, WS, RD, sea)
	local n = nx * nz
	local INF = 1e9
	for _ = 1, 6 do
		local ns = 0
		for j = 1, n do
			local l = floor(WS[j])
			if l > H[j] then
				DLV[j] = l
				local x, z = (j - 1) % nx, floor((j - 1) / nx)
				local edge = x == 0 or z == 0 or x == nx - 1 or z == nz - 1
				if edge or RD[j] > 1.5 or (l <= sea and not INL[j]) then
					DFL[j] = l -- a way out
				else
					DFL[j] = INF; ns = ns + 1; DSL[ns] = j
				end
			else
				DLV[j] = false; DFL[j] = false
			end
		end
		if ns == 0 then return end
		-- spill level: the lowest level water can leave at (a flood from
		-- the ways out, lowest levels first; levels are whole nodes)
		local lo, hi = INF, -INF
		for j = 1, n do
			local l = DLV[j]
			if l then
				if l < lo then lo = l end
				if l > hi then hi = l end
			end
		end
		for l = lo, hi do DBK[l - lo + 1] = false end
		local function push(l, j)
			local b = l - lo + 1
			local t = DBK[b]
			if not t then t = {}; DBK[b] = t end
			t[#t + 1] = j
		end
		for j = 1, n do
			if DFL[j] and DFL[j] < INF then push(DFL[j], j) end
		end
		for l = lo, hi do
			local t = DBK[l - lo + 1]
			if t then
				local q = 1
				while q <= #t do
					local j = t[q]; q = q + 1
					if DFL[j] == l then
						for _, k in ipairs({j - 1, j + 1, j - nx, j + nx}) do
							local f = DFL[k]
							if f and f > l then
								local nl = DLV[k]
								if nl < l then nl = l end
								if nl < f then DFL[k] = nl; push(nl, k) end
							end
						end
					end
				end
			end
		end
		-- A pool behind a low sill fills to the sill, as real water does:
		-- shallow pools (1-2 nodes below their spill level) are raised to it
		-- where the dry ground around holds the water, so a wide river keeps
		-- a flat surface right up to its banks.
		local any = false
		if FLAT_RIVERS then
			for j = 1, n do
				local l, f = DLV[j], DFL[j]
				if l and f and f < INF and f > l and f - l <= 2 then
					local ok = true
					for _, k in ipairs({j - 1, j + 1, j - nx, j + nx}) do
						if k >= 1 and k <= n and not DLV[k] and H[k] < f + 1 then ok = false; break end
					end
					if ok then WS[j] = f; DLV[j] = f; any = true end
				end
			end
		end
		-- lower the water blocking each remaining pool to the pool's level
		for q = 1, ns do
			local d = DSL[q]
			local ld = DLV[d]
			if DFL[d] == ld then
				local best = false
				for _, k in ipairs({d - 1, d + 1, d - nx, d + nx}) do
					local lk = DLV[k]
					if lk and lk < ld and DFL[k] == ld and RD[k] <= 1.5 then
						if not best or lk > best then best = lk end
					end
				end
				if best then
					WS[d] = best
					if H[d] > best - 1 then H[d] = best - 1 end
					any = true
				end
			end
		end
		if not any then return end
	end
end

-- Base level of a dry wash: the surface of the water it drains into, found
-- by following the grid's flow directions downstream to the first wet
-- stream, lake or the sea (a dry basin with no way out: its floor). A
-- winding slot never cuts below it. It comes from the world grid, so it is
-- the same in every chunk. (Kept in slot_maps to spare main chunk locals.)
slot_maps.bcache, slot_maps.nbcache = {}, 0
function slot_maps.trace(ci, sea)
	local cache = slot_maps.bcache
	local b = cache[ci]
	if b then return b end
	local path, np = {}, 0
	local c = ci
	for _ = 1, 4000 do
		b = cache[c]
		if b then break end
		np = np + 1; path[np] = c
		local d, l = dem[c], lakes[c]
		if l > d then b = l; break end
		if d <= sea then b = sea; break end
		-- (a stream is wet from humidity 25 upstream: see dryness)
		if cwup[c] >= 25 then b = d; break end
		local dir = dirs[c]
		local x, z = (c - 1) % X, floor((c - 1) / X)
		if dir == 1 then z = z + 1 elseif dir == 2 then x = x + 1
		elseif dir == 3 then z = z - 1 elseif dir == 4 then x = x - 1
		else b = d; break end
		if x < 0 or z < 0 or x >= X or z >= Z then b = d; break end
		c = z * X + x + 1
	end
	b = b or dem[c]
	if slot_maps.nbcache > 200000 then
		cache = {}; slot_maps.bcache = cache; slot_maps.nbcache = 0
	end
	for k = 1, np do cache[path[k]] = b end
	slot_maps.nbcache = slot_maps.nbcache + np
	return b
end
-- Base level at a column: bilinear between grid corners, each corner the
-- highest base level of the cells around it (so a slot keeps above the
-- water of every wash near it, and the level has no steps).
function slot_maps.base_at(wx, wz, sea)
	if not cwup then return -1e9 end
	local gx, gz = (wx + map_offset.x) / blocksize, (wz + map_offset.z) / blocksize
	local ix, iz = floor(gx), floor(gz)
	local fx, fz = gx - ix, gz - iz
	local function corner(cx, cz)
		local m = -1e9
		for dz = -1, 1 do
			local zz = cz + dz
			if zz >= 0 and zz < Z then
				for dx = -1, 1 do
					local xx = cx + dx
					if xx >= 0 and xx < X then
						local v = slot_maps.trace(zz * X + xx + 1, sea)
						if v > m then m = v end
					end
				end
			end
		end
		return m
	end
	local a, b = corner(ix, iz), corner(ix + 1, iz)
	local c, d = corner(ix, iz + 1), corner(ix + 1, iz + 1)
	local u = a + (b - a) * fx
	return u + (c + (d - c) * fx - u) * fz
end

local CDW = {}
-- Distance (nodes, chamfer) from each column to the nearest water column,
-- into CDW. With sea given, ground below it counts as water too (the sea
-- is filled by the mapgen, so WS does not show it), except closed basins.
local function water_distance(nx, nz, H, WS, sea)
	local n = nx * nz
	local INF = 1e9
	for j = 1, n do
		CDW[j] = (floor(WS[j]) > H[j] or (sea and H[j] < sea and not INL[j])) and 0 or INF
	end
	local d1, d2 = 1, 1.4142
	for z = 0, nz - 1 do
		local r = z * nx
		for x = 0, nx - 1 do
			local j = r + x + 1
			local d = CDW[j]
			if d > 0 then
				if x > 0 and CDW[j - 1] + d1 < d then d = CDW[j - 1] + d1 end
				if z > 0 then
					local u = j - nx
					if CDW[u] + d1 < d then d = CDW[u] + d1 end
					if x > 0 and CDW[u - 1] + d2 < d then d = CDW[u - 1] + d2 end
					if x < nx - 1 and CDW[u + 1] + d2 < d then d = CDW[u + 1] + d2 end
				end
				CDW[j] = d
			end
		end
	end
	for z = nz - 1, 0, -1 do
		local r = z * nx
		for x = nx - 1, 0, -1 do
			local j = r + x + 1
			local d = CDW[j]
			if d > 0 then
				if x < nx - 1 and CDW[j + 1] + d1 < d then d = CDW[j + 1] + d1 end
				if z < nz - 1 then
					local u = j + nx
					if CDW[u] + d1 < d then d = CDW[u] + d1 end
					if x > 0 and CDW[u - 1] + d2 < d then d = CDW[u - 1] + d2 end
					if x < nx - 1 and CDW[u + 1] + d2 < d then d = CDW[u + 1] + d2 end
				end
				CDW[j] = d
			end
		end
	end
end

local SCJ, SCF, SLB, SLB2 = {}, {}, {}, {}
local function dry_streams(x0, z0, nx, nz, H, WS, RD, RW, sea, GEO)
	local key = nx * 65536 + nz
	local sm = slot_maps[key]
	local wind = S.winding_slots
	if not sm then
		local size = {x = nx, y = nz, z = 1}
		local function np(seed, spread, oct)
			return {offset = 0, scale = 1, spread = {x = spread, y = spread, z = spread},
				seed = seed + G.seed_offset, octaves = oct, persistence = 0.5,
				lacunarity = 2, flags = "eased"}
		end
		sm = {
			-- which reaches are canyons (large patches)
			ValueNoiseMap({offset = 0, scale = 1, spread = {x = 700, y = 700, z = 700},
				seed = 6113 + G.seed_offset, octaves = 2, persistence = 0.5,
				lacunarity = 2, flags = "eased"}, size),
			-- depth and width along the canyon
			ValueNoiseMap({offset = 0.5, scale = 0.5, spread = {x = 90, y = 90, z = 90},
				seed = 6114 + G.seed_offset, octaves = 2, persistence = 0.5,
				lacunarity = 2, flags = "eased"}, size),
		}
		if wind then
			-- bends (sideways shift of the course) and width
			sm[3] = ValueNoiseMap(np(6115, 30, 1), size)
			sm[4] = ValueNoiseMap(np(6116, 30, 1), size)
			sm[5] = ValueNoiseMap(np(6117, 20, 2), size)
			-- tighter bends on top of the broad ones
			sm[6] = ValueNoiseMap(np(6118, 10, 1), size)
			sm[7] = ValueNoiseMap(np(6119, 10, 1), size)
		end
		slot_maps[key] = sm
	end
	local p0 = {x = x0, y = z0}
	sm[1]:get_2d_map_flat(p0, SN)
	sm[2]:get_2d_map_flat(p0, SD)
	local WX, WZ, WW = slot_maps.WX, slot_maps.WZ, slot_maps.WW
	local BX, BZ = slot_maps.BX, slot_maps.BZ
	if wind then
		sm[3]:get_2d_map_flat(p0, WX)
		sm[4]:get_2d_map_flat(p0, WZ)
		sm[5]:get_2d_map_flat(p0, WW)
		sm[6]:get_2d_map_flat(p0, BX)
		sm[7]:get_2d_map_flat(p0, BZ)
	end
	G.climate(x0, z0, nx, nz, SHT, SHU)
	-- noise value above which a reach is a canyon (value noise ~ N(0, 0.4))
	local cut = 0.5 - SLOT_SHARE
	-- Lakes (water outside a channel), widened by 5 nodes: streams running
	-- through or into them keep their water and are not cut.
	local n = nx * nz
	for j = 1, n do SL[j] = RD[j] > 1.5 and WS[j] > H[j] end
	for _ = 1, 5 do
		for j = 1, n do SL2[j] = SL[j] end
		for z = 1, nz - 2 do
			local r = z * nx
			for x = 1, nx - 2 do
				local j = r + x + 1
				if not SL2[j] and (SL2[j - 1] or SL2[j + 1] or SL2[j - nx] or SL2[j + nx]) then
					SL[j] = true
				end
			end
		end
	end
	-- how dry a stream column is: 0 wet .. 1 dry (above 0.5: a dry wash).
	-- Dry unless wet water reaches it from upstream (or, in worlds without
	-- that map, by the local humidity).
	local function dryness(k)
		local wu = EWU[k]
		if wu and wu >= 0 then
			return 1 - smoothstep(12, 38, wu) -- 0.25..0.75 (x50)
		end
		return 1 - smoothstep(22, 34, SHU[k])
	end
	-- 1. no water in dry streams; 2. slot canyon floors (applied below)
	local ncut = 0
	for j = 1, n do
		local rd, rw = RD[j], RW[j]
		if rd < 3 and rw < DRY_MAXW and not SL[j] then
			local dry = dryness(j)
			if dry > 0.5 then
				local h = H[j]
				if rd == 0 and WS[j] > h then WS[j] = -1e9 end
				if SLOTS and not wind then
					local dm = SD[j]
					local extra = 0.5 + 1.5 * dm -- wall offset from the channel
					if rd < extra then
						local m = smoothstep(cut - 0.08, cut + 0.08, SN[j] * 0.5 + 0.5)
						local depth = (8 + 32 * dm) * m * (dry - 0.5) * 2
							* smoothstep(sea + 12, sea + 40, h)
						if depth >= 3 then
							local f = h - depth
							if f < sea + 3 then f = sea + 3 end
							local jx, jz = (j - 1) % nx, floor((j - 1) / nx)
							if f < h and jx > 0 and jx < nx - 1 and jz > 0 and jz < nz - 1 then
								ncut = ncut + 1; SCJ[ncut] = j; SCF[ncut] = f
							end
						end
					end
				end
			end
		end
	end
	if SLOTS and wind then
		-- (distance to wet water: a slot opens out to meet the stream or
		-- lake it runs into, full depth only 24 nodes away from it)
		water_distance(nx, nz, H, WS)
		-- Winding slots: a column is in the slot if the stream course,
		-- looked up a few nodes to the side (shifted by smooth noise), is
		-- a dry wash within the slot's half-width there. So the slot bends
		-- back and forth across the course, and narrows and widens.
		for z = 0, nz - 1 do
			for x = 0, nx - 1 do
				local j = z * nx + x + 1
				local h = H[j]
				if x > 0 and x < nx - 1 and z > 0 and z < nz - 1 and not SL[j]
						and floor(WS[j]) <= h then
					-- the course's distance at the shifted point (bilinear, so
					-- the slot's walls are smooth)
					local fx, fz = x + 3 * WX[j] + 0.8 * BX[j], z + 3 * WZ[j] + 0.8 * BZ[j]
					if fx < 0 then fx = 0 elseif fx > nx - 2 then fx = nx - 2 end
					if fz < 0 then fz = 0 elseif fz > nz - 2 then fz = nz - 2 end
					local ix, iz = floor(fx), floor(fz)
					fx, fz = fx - ix, fz - iz
					local k0 = iz * nx + ix + 1
					local r00, r10 = min(RD[k0], 9), min(RD[k0 + 1], 9)
					local r01, r11 = min(RD[k0 + nx], 9), min(RD[k0 + nx + 1], 9)
					local a = r00 + (r10 - r00) * fx
					local rdk = a + (r01 + (r11 - r01) * fx - a) * fz
					local k = (iz + floor(fz + 0.5)) * nx + ix + floor(fx + 0.5) + 1
					-- half-width: pinches of a node or two, chambers of five
					local half = 0.45 + 1.6 * smoothstep(-0.2, 0.55, WW[j])
					if rdk < half and RW[k] < DRY_MAXW and not SL[k] then
						local dry = dryness(k)
						if dry > 0.5 then
							local dm = SD[k]
							local m = smoothstep(cut - 0.08, cut + 0.08, SN[k] * 0.5 + 0.5)
							local depth = (8 + 32 * dm) * m * (dry - 0.5) * 2
								* smoothstep(sea + 12, sea + 40, h)
								* smoothstep(3, 24, CDW[j])
							if depth >= 3 then
								local f = h - depth
								if f < sea + 3 then f = sea + 3 end
								local bl = slot_maps.base_at(x0 + x, z0 + z, sea) + 1
								if f < bl then f = bl end
								if f < h then
									ncut = ncut + 1; SCJ[ncut] = j; SCF[ncut] = f
								end
							end
						end
					end
				end
			end
		end
	end
	if ncut == 0 then return end
	-- Canyon floors drain: every low stretch is filled up to its lowest way
	-- out (the river or lake it meets, or open ground where the canyon
	-- fades out). So a canyon never cuts below the water it joins (no water
	-- pouring in) and never dips below it on the way (no closed sinks).
	local INF = 1e9
	for j = 1, n do
		local w = floor(WS[j])
		SLB[j] = w > H[j] and w or H[j]
	end
	for q = 1, ncut do SLB[SCJ[q]] = INF; SLB2[SCJ[q]] = SCF[q] end
	for it = 1, wind and 0 or 60 do
		local changed = false
		local q0, q1, qs = 1, ncut, 1
		if it % 2 == 0 then q0, q1, qs = ncut, 1, -1 end
		for q = q0, q1, qs do
			local j = SCJ[q]
			local m = SLB[j - 1]
			local c = SLB[j + 1]; if c < m then m = c end
			c = SLB[j - nx]; if c < m then m = c end
			c = SLB[j + nx]; if c < m then m = c end
			local f = SLB2[j]
			if m > f then f = m end
			if f < SLB[j] then SLB[j] = f; changed = true end
		end
		if not changed then break end
	end
	if wind then
		-- Winding slots: the floor is found from nearby columns only, so it
		-- does not change with the chunk (a drain fill can be held up by a
		-- sill any distance down the slot). It stays above the surface of
		-- any water within 4 nodes, so a slot never cuts below the stream
		-- it joins; small closed dips are left as potholes.
		for q = 1, ncut do
			local j = SCJ[q]
			local x, z = (j - 1) % nx, floor((j - 1) / nx)
			local f = SCF[q]
			for dz = -4, 4 do
				local zz = z + dz
				if zz >= 0 and zz < nz then
					for dx = -4, 4 do
						local xx = x + dx
						if xx >= 0 and xx < nx then
							local k = zz * nx + xx + 1
							local w = floor(WS[k])
							if w > H[k] and w > f then f = w end
						end
					end
				end
			end
			SLB[j] = f
		end
		-- Level it: no column more than a node above its lowest neighbour,
		-- so shelves become ramps (three passes, each from the last: a
		-- reach of three nodes).
		for _ = 1, 3 do
			for q = 1, ncut do
				local j = SCJ[q]
				local m = SLB[j]
				local c = SLB[j - 1] + 1; if c < m then m = c end
				c = SLB[j + 1] + 1; if c < m then m = c end
				c = SLB[j - nx] + 1; if c < m then m = c end
				c = SLB[j + nx] + 1; if c < m then m = c end
				SCF[q] = m
			end
			for q = 1, ncut do SLB[SCJ[q]] = SCF[q] end
		end
	end
	for q = 1, ncut do
		local j = SCJ[q]
		local f = SCF[q]
		if SLB[j] > f then f = SLB[j] end
		if wind then f = SLB[j] end
		f = floor(f + 0.5)
		if f < H[j] then
			if wind then
				-- (a cut of a few nodes is a groove, not a slot to undercut)
				GEO[j] = bor(GEO[j], H[j] - f >= 6 and 1536 or 1024)
			end
			H[j] = f
			WS[j] = -1e9
		end
	end
end

-- Narrow streams: make water connect through edges, not only corners, and
-- close one-column breaks. Decisions use only the original wet flags of a
-- column's direct neighbours, so chunks agree at their borders.
local WET, NWS = {}, {}
join_streams = function(nx, nz, H, WS, RD)
	local n = nx * nz
	for j = 1, n do
		local w = WS[j]
		WET[j] = floor(w) > H[j]
		NWS[j] = false
	end
	for z = 1, nz - 2 do
		local r = z * nx
		for x = 1, nx - 2 do
			local j = r + x + 1
			if WET[j] then
				-- diagonal pairs (j, j+nx+1) and (j, j+nx-1)
				for s = -1, 1, 2 do
					local k = j + nx + s
					if WET[k] then
						local a, b = j + s, j + nx -- the two shared edge neighbours
						if not WET[a] and not WET[b] then
							local c = H[a] <= H[b] and a or b
							local wl = min(floor(WS[j]), floor(WS[k]))
							if not NWS[c] or wl < NWS[c] then NWS[c] = wl end
						end
					end
				end
			elseif RD[j] < 4 then
				local wl
				if WET[j - 1] and WET[j + 1] then wl = min(floor(WS[j - 1]), floor(WS[j + 1])) end
				if WET[j - nx] and WET[j + nx] then
					local w2 = min(floor(WS[j - nx]), floor(WS[j + nx]))
					wl = wl and min(wl, w2) or w2
				end
				if wl and (not NWS[j] or wl < NWS[j]) then NWS[j] = wl end
			end
		end
	end
	for j = 1, n do
		local wl = NWS[j]
		if wl then
			WS[j] = wl
			if H[j] > wl - 1 then H[j] = wl - 1 end
		end
	end
end

-- Water must not stand above the ground beside it: cap each wet column's
-- level at the height of its dry edge neighbours (one node lower for
-- streams), and keep its bed below that level. Uses the flags before the pass, so chunks agree at borders.
local CAPL = {}
local function contain_water(nx, nz, H, WS, sea, RD)
	local n = nx * nz
	for j = 1, n do WET[j] = floor(WS[j]) > H[j]; CAPL[j] = false end
	for z = 1, nz - 2 do
		local r = z * nx
		for x = 1, nx - 2 do
			local j = r + x + 1
			if WET[j] then
				local l = floor(WS[j])
				local m = 1e9
				-- (the sea covers ground below sea level)
				local k = j - 1
				if not WET[k] then local h = INL[k] and H[k] or max(H[k], sea); if h < m then m = h end end
				k = j + 1
				if not WET[k] then local h = INL[k] and H[k] or max(H[k], sea); if h < m then m = h end end
				k = j - nx
				if not WET[k] then local h = INL[k] and H[k] or max(H[k], sea); if h < m then m = h end end
				k = j + nx
				if not WET[k] then local h = INL[k] and H[k] or max(H[k], sea); if h < m then m = h end end
				-- Streams: one node of freeboard. Where a stream steps down,
				-- flowing water lands on the water below and spreads one node
				-- above it; the banks must hold that too.
				-- (only where a bank is near: not out in a lake)
				if RD[j] < 2 and m < 1e9 then m = m - 1 end
				if m < l then CAPL[j] = m end
			end
		end
	end
	for j = 1, n do
		local m = CAPL[j]
		if m then
			WS[j] = m
			if H[j] > m - 1 then H[j] = m - 1 end
		end
	end
end

-- Streams cut down to the water they flow into. Where a creek meets
-- deeper water (a river in a valley, a gorge, the sea below a cliff), its
-- channel is cut down from the meeting point upstream. In "gully" areas the
-- channel drops up to 1 node per column: a cascading gully through the
-- bank. In "waterfall" areas it climbs only slowly for 6-24 columns,
-- carving a gorge into the land, and the rest of the height is one
-- vertical waterfall at the head of the gorge. Lakes keep their level.
-- RELAX iterations reach RELAX columns upstream; generate_columns works on
-- an area RELAX wider on each side, so chunks agree at their borders.
local RELAX = 24
local MARGIN = 34 -- creek gorges reach RELAX columns, their walls 8 more; canyon walls 34
local FALLS = CONF.get_bool("waterfalls", true)
local FALL_SHARE = tonumber(CONF.get("waterfall_share")) or 0.45
local LOG_FALLS = CONF.get_bool("log_waterfalls", false)
local FALL_CELL = 96   -- areas that share gully/waterfall behaviour
local FALL_MIN = 4     -- smallest drop treated as a waterfall
local GORGE_RISE = 0.15 -- gorge floor rise per column
local LV, LV2, LKM, LKM2, SIDX, INC, GM, DS, DS2, LIP = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
local LOWA, CT, WN1, WN2 = {}, {}, {}, {}
local CD_CUR = {} -- canyon depth of the current work area
local CANC = {}   -- creek columns cut down by canyon walls
local CS = {}     -- canyon mode: lowest slot level (source level + gentle rise)
local SLOT = {}
local CTD = {}    -- distance from a column to the nearest carving channel
local FALL_RIM = S.fall_rim
local RIM_PUSH = 3 -- the head of a gorge is cut this far back into the rim
local function cell_rand(cx, cz, k)
	local n = (cx * 73856093 + cz * 19349663 + k * 83492791 + G.seed_offset) % 2147483647
	n = (n * 48271) % 2147483647
	n = (n * 48271) % 2147483647
	return n / 2147483647
end
-- Walls around a lowered channel (a creek gorge, or a canyon): the ground
-- slopes up from a narrow floor to the rim, wider at the top, with
-- wandering, uneven walls, and never lower than 1 above the water beside
-- it. In canyon mode the creeks crossing the walls are cut down with them
-- (relax_streams then lets them cascade or fall into the canyon).
local function carve_walls(ex0, ez0, nx, nz, H, WS, RD, src, nsrc, canyon)
	local n = nx * nz
	for j = 1, n do CT[j] = false; CS[j] = 1e9; CTD[j] = 0 end
	for z = 0, nz - 1 do
		local wz = (ez0 + z) * 0.13
		local r = z * nx
		for x = 0, nx - 1 do
			local wx = (ex0 + x) * 0.13
			WN1[r + x + 1] = msin(wx + 1.7 * msin(wz * 0.7)) * mcos(wz * 1.1 + 1.3 * msin(wx * 0.6))
			WN2[r + x + 1] = msin(wx * 0.41 + wz * 0.29 + 0.7) * 0.5 + 0.5
		end
	end
	for q = 1, nsrc do
		local j = src[q]
		local l = floor(WS[j])
		local jx, jz = (j - 1) % nx, floor((j - 1) / nx)
		local depth = 0
		-- depth of the cut: highest dry neighbour above the water
		for _, k in ipairs({j - 1, j + 1, j - nx, j + nx}) do
			if k >= 1 and k <= n and not (floor(WS[k]) > H[k]) and H[k] - l > depth then depth = H[k] - l end
		end
		if depth >= 2 then
			local R = min(canyon and MARGIN or 8, ceil(depth / (canyon and 2 or 1.6)) + 1)
			local wf = 0.5 + depth * 0.05
			for dz = -R, R do
				local zz = jz + dz
				if zz >= 0 and zz < nz then
					for dx = -R, R do
						local xx = jx + dx
						if xx >= 0 and xx < nx and (dx ~= 0 or dz ~= 0) then
							local w = zz * nx + xx + 1
							local wn, wn2 = WN1[w], WN2[w]
							local r = sqrt(dx * dx + dz * dz) + 1.2 * wn - wf
							local g = l + 1 + (r > 0 and r or 0)
								* (canyon and 2 + 1.5 * wn2 or 1.5 + 1.8 * wn2)
							if not CT[w] or g < CT[w] then CT[w] = g end
							local dd = sqrt(dx * dx + dz * dz)
							if CTD[w] == 0 or dd < CTD[w] then CTD[w] = dd end
							if canyon then
								local sl = l + 0.15 * sqrt(dx * dx + dz * dz)
								if sl < CS[w] then CS[w] = sl end
							end
						end
					end
				end
			end
		end
	end
	-- creeks crossing canyon walls are cut down with them
	if canyon then
		for j = 1, n do CANC[j] = false end
		for j = 1, n do
			local g = CT[j]
			if g and floor(WS[j]) > H[j] and RD[j] <= 1.5 and not (CD_CUR[j] > 1) then
				-- a slot at the canyon floor (rising gently) back to where
				-- the wall meets the creek's own level, then one fall
				local nl = floor(CS[j])
				if nl < floor(WS[j]) then
					WS[j] = nl
					if H[j] > nl - 1 then H[j] = nl - 1 end
					CANC[j] = true
				end
			end
		end
	end
	if FALL_RIM then
		-- The head of a gorge is cut back into the rim: higher water (the
		-- river above a waterfall, a creek above a canyon) within RIM_PUSH
		-- columns of the channel is cut away, so the falls pour from a
		-- face set back in an open alcove instead of from a spur.
		-- (from the edge inwards, one column per pass, so no pits are
		-- left inside the river)
		for _ = 1, RIM_PUSH do
			local nc = 0
			for z = 1, nz - 2 do
				local r = z * nx
				for x = 1, nx - 2 do
					local j = r + x + 1
					local g = CT[j]
					local w = floor(WS[j])
					if g and CTD[j] > 0 and CTD[j] <= RIM_PUSH and w > H[j] and w >= g + 3 then
						for _, k in ipairs({j - 1, j + 1, j - nx, j + nx}) do
							local wk = floor(WS[k])
							if not (wk > H[k]) or wk < w - 2 then
								nc = nc + 1; SLOT[nc] = j
								break
							end
						end
					end
				end
			end
			if nc == 0 then break end
			for q = 1, nc do
				local j = SLOT[q]
				local g = floor(CT[j] + 0.5)
				if g < H[j] then H[j] = g end
				WS[j] = H[j]
			end
		end
	end
	for j = 1, n do
		local g = CT[j]
		local g0 = g
		if g and g < H[j] and not (floor(WS[j]) > H[j]) and FALL_RIM then
			-- Ground nearer to higher water than to the channel carving it
			-- keeps its height (blended over RIM_PUSH columns): the gorge
			-- ends in a cliff at the head of the fall, and the land around
			-- the river above it is not cut down to a shelf.
			local jx, jz = (j - 1) % nx, floor((j - 1) / nx)
			local dc, gh = CTD[j], g + 3
			local R = dc + 0.5
			if R > 8 then R = 8 end
			local Ri = floor(R)
			local dh2 = R * R
			for dz = -Ri, Ri do
				local zz = jz + dz
				if zz >= 0 and zz < nz then
					for dx = -Ri, Ri do
						local xx = jx + dx
						local d2 = dx * dx + dz * dz
						if xx >= 0 and xx < nx and d2 < dh2 then
							local k = zz * nx + xx + 1
							local wk = floor(WS[k])
							if wk > H[k] and wk >= gh then dh2 = d2 end
						end
					end
				end
			end
			if dh2 < R * R then
				local f = smoothstep(-0.5, RIM_PUSH, dc - sqrt(dh2))
				g = g + (H[j] - g) * f
			end
		end
		if g and g < H[j] and not (floor(WS[j]) > H[j]) then
			g = floor(g + 0.5)
			-- Water nearby is held in a recess, never on a fin: the ground
			-- stays above it out to 1.5 columns, then falls 1.5 per column.
			local jx, jz = (j - 1) % nx, floor((j - 1) / nx)
			for dz = -4, 4 do
				local zz = jz + dz
				if zz >= 0 and zz < nz then
					for dx = -4, 4 do
						local xx = jx + dx
						if xx >= 0 and xx < nx then
							local k = zz * nx + xx + 1
							local wk = floor(WS[k])
							-- (with rims, higher water is the rim's job: holding
							-- the ground at its level here would leave fins
							-- of rock beside the falls)
							if wk > H[k] and wk + 1 > g and not (FALL_RIM and wk >= g0 + 3) then
								local d = sqrt(dx * dx + dz * dz) - 1.5
								local b = wk + 1 - (d > 0 and 1.5 * d or 0)
								if b > g then g = floor(b + 0.5) end
							end
						end
					end
				end
			end
			if g < H[j] then
				H[j] = g
				if WS[j] > g then WS[j] = g end -- stays dry
			end
		end
	end
end

local function relax_streams(ex0, ez0, nx, nz, H, WS, RD, CD, sea)
	local n = nx * nz
	for j = 1, n do
		local wet = floor(WS[j]) > H[j]
		LKM[j] = wet and RD[j] > 1.5
		if wet then LV[j] = floor(WS[j])
		elseif H[j] < sea and not INL[j] then LV[j] = sea
		else LV[j] = false end
		DS[j] = CANC[j] and 1e9 or 0
	end
	-- lakes, widened by 2
	for _ = 1, 2 do
		for j = 1, n do LKM2[j] = LKM[j] end
		for z = 1, nz - 2 do
			local r = z * nx
			for x = 1, nx - 2 do
				local j = r + x + 1
				if not LKM2[j] and (LKM2[j - 1] or LKM2[j + 1] or LKM2[j - nx] or LKM2[j + nx]) then
					LKM[j] = true
				end
			end
		end
	end
	local ns = 0
	for z = 1, nz - 2 do
		local r = z * nx
		for x = 1, nx - 2 do
			local j = r + x + 1
			if LV[j] and not LKM[j] and floor(WS[j]) > H[j] then
				ns = ns + 1; SIDX[ns] = j
				local cx, cz = floor((ex0 + x) / FALL_CELL), floor((ez0 + z) / FALL_CELL)
				if CANC[j] then
					INC[j], GM[j] = 0, 0 -- already cut (side slot of a canyon)
				elseif FALLS and cell_rand(cx, cz, 1) < FALL_SHARE then
					INC[j], GM[j] = GORGE_RISE, 6 + floor(cell_rand(cx, cz, 2) * 11)
				else
					INC[j], GM[j] = 1, RELAX
				end
			end
		end
	end
	local nlow = 0
	if ns == 0 then return end
	for j = 1, n do LV2[j], DS2[j] = LV[j], 0 end
	for _ = 1, RELAX do
		local changed = false
		for q = 1, ns do
			local j = SIDX[q]
			local best, bd = LV[j], DS[j]
			local inc, gm = INC[j], GM[j]
			local k = j - 1
			local v = LV[k]
			if v and v + inc < best and DS[k] < gm then best, bd = v + inc, DS[k] + 1 end
			k = j + 1; v = LV[k]
			if v and v + inc < best and DS[k] < gm then best, bd = v + inc, DS[k] + 1 end
			k = j - nx; v = LV[k]
			if v and v + inc < best and DS[k] < gm then best, bd = v + inc, DS[k] + 1 end
			k = j + nx; v = LV[k]
			if v and v + inc < best and DS[k] < gm then best, bd = v + inc, DS[k] + 1 end
			if best < LV[j] then LV2[j], DS2[j] = best, bd; changed = true end
		end
		if not changed then break end
		for q = 1, ns do local j = SIDX[q]; LV[j], DS[j] = LV2[j], DS2[j] end
	end
	for q = 1, ns do
		local j = SIDX[q]
		local l = floor(LV[j])
		local a = floor(WS[j]) - l
		if a > 0 then
			WS[j] = l
			if H[j] > l - 1 then H[j] = l - 1 end
			if a >= 3 and not (CD[j] > 1) then nlow = nlow + 1; LOWA[nlow] = j end
		end
	end

	if nlow > 0 then carve_walls(ex0, ez0, nx, nz, H, WS, RD, LOWA, nlow, false) end
	if not FALLS then return end

	-- Waterfalls: a stream column (the lip) next to water at least FALL_MIN
	-- lower (the base). The falling water gets rock walls at lip height on
	-- both sides, and lands in a plunge pool.
	for j = 1, n do LIP[j] = false end
	for q = 1, ns do
		local j = SIDX[q]
		local lj = floor(WS[j])
		if lj > H[j] then
			for d = 1, 4 do
				local k = d == 1 and j - 1 or d == 2 and j + 1 or d == 3 and j - nx or j + nx
				local lk = floor(WS[k])
				if lk > H[k] and lj - lk >= FALL_MIN and (not LIP[k] or lj > LIP[k][1]) then
					LIP[k] = {lj, k - j}
				end
			end
		end
	end
	for z = 2, nz - 3 do
		local r = z * nx
		for x = 2, nx - 3 do
			local k = r + x + 1
			local lp = LIP[k]
			if lp then
				local lip, u = lp[1], lp[2] -- u: step from lip to base
				local lk = floor(WS[k])
				local drop = lip - lk
				if LOG_FALLS and x >= RELAX and x < nx - RELAX and z >= RELAX and z < nz - RELAX then
					core.log("action", ("[geoform] waterfall %d %d drop %d lip %d"):format(
						ex0 + x, ez0 + z, drop, lip))
				end
				local pv = (u == 1 or u == -1) and nx or 1 -- across the flow
				-- plunge pool, deepest under the fall
				local pd = 2 + floor(drop / 6)
				if pd > 8 then pd = 8 end
				if H[k] > lk - 1 - pd then H[k] = lk - 1 - pd end
				for _, w in ipairs({k + u, k + u + pv, k + u - pv}) do
					if floor(WS[w]) > H[w] and H[w] > lk - pd then H[w] = lk - pd end
				end
			end
		end
	end
end

-- Expanded work area (RELAX more on each side) and its arrays.
local EH, EWS, EGEO, ELAVA, ERD, ERW, ECD, CSRC = {}, {}, {}, {}, {}, {}, {}, {}

----------------------------------------------------------------------------
-- Crags: jagged summits on high ground. Ridged noise (1 - |n|, sharpened)
-- is added on top of the columns: knife-edge aretes ~90 nodes apart, and
-- spires ~30 apart standing mostly on those crests. A slow regional noise
-- decides which ranges are jagged, so others stay rounded or flat-topped.
-- Crags fade out towards rivers, dry stream beds, lakes and volcano cones,
-- and they only ever raise dry ground (so no water can spill out).
-- Then the height limits: summits level off smoothly below max_height
-- (from 80 below it, so crag tops are compressed, not cut flat),
-- and nothing goes below -max_depth.
----------------------------------------------------------------------------

local CRAGS = S.crags or 0
local MAXH, MAXD = S.max_height or 0, S.max_depth or 0
local CR_AMP = 70 * S.vscale * CRAGS     -- tallest crag, nodes
local CR_LO, CR_HI = 170 * S.vscale, 400 * S.vscale -- fade in over this height above sea
local band = bit.band

local rotated_noise
do
local RBUF = {}
local rot_maps = {}
function rotated_noise(np, ang, x0, z0, nx, nz, out)
	local c, s = math.cos(ang), math.sin(ang)
	-- rotated coordinates of the area's corners
	local umin, umax, vmin, vmax = 1e18, -1e18, 1e18, -1e18
	for _, p in ipairs({{x0, z0}, {x0 + nx - 1, z0}, {x0, z0 + nz - 1}, {x0 + nx - 1, z0 + nz - 1}}) do
		local u, v = p[1] * c - p[2] * s, p[1] * s + p[2] * c
		if u < umin then umin = u end
		if u > umax then umax = u end
		if v < vmin then vmin = v end
		if v > vmax then vmax = v end
	end
	local u0, v0 = floor(umin), floor(vmin)
	local w, h = floor(umax) - u0 + 2, floor(vmax) - v0 + 2
	local key = np.seed * 1e8 + w * 10000 + h
	local m = rot_maps[key]
	if not m then
		m = ValueNoiseMap(np, {x = w, y = h, z = 1})
		rot_maps[key] = m
	end
	m:get_2d_map_flat({x = u0, y = v0}, RBUF)
	local j = 0
	for z = z0, z0 + nz - 1 do
		for x = x0, x0 + nx - 1 do
			j = j + 1
			local u, v = x * c - z * s - u0, x * s + z * c - v0
			local ui, vi = floor(u), floor(v)
			local uf, vf = u - ui, v - vi
			local i0 = vi * w + ui + 1
			local a = RBUF[i0] + (RBUF[i0 + 1] - RBUF[i0]) * uf
			local b = RBUF[i0 + w] + (RBUF[i0 + w + 1] - RBUF[i0 + w]) * uf
			out[j] = a + (b - a) * vf
		end
	end
end
end

-- Crag potential at column j of an area starting at ex0, ez0 (nx wide),
-- interpolated between grid points.
local function crag_at(ex0, ez0, nx, j)
	local x = ex0 + (j - 1) % nx
	local z = ez0 + floor((j - 1) / nx)
	local fx = (x + map_offset.x) / blocksize
	local fz = (z + map_offset.z) / blocksize
	local ix, iz = floor(fx), floor(fz)
	if ix < 0 or iz < 0 or ix >= X - 1 or iz >= Z - 1 then return 0 end
	fx, fz = fx - ix, fz - iz
	local i0 = iz * X + ix + 1
	local a = ccrag[i0] + (ccrag[i0 + 1] - ccrag[i0]) * fx
	local b = ccrag[i0 + X] + (ccrag[i0 + X + 1] - ccrag[i0 + X]) * fx
	return (a + (b - a) * fz) * (1 / 255)
end


local crags
do
local crag_maps = {}
local CRJ, CRA, CRS = {}, {}, {}
function crags(ex0, ez0, nx, nz, H, WS, RD, GEO, sea)
	local n = nx * nz
	local hm = -1e9
	for j = 1, n do if H[j] > hm then hm = H[j] end end
	if hm < sea + CR_LO then return end
	-- The two ridged layers are sampled in rotated coordinates (bilinear,
	-- from a map over the rotated box), so the value noise lattice does
	-- not show as a square pattern along the world axes.
	local cm = crag_maps[1]
	if not cm then
		local function np(seed, spread, oct, pers)
			return {offset = 0, scale = 1, seed = seed,
				spread = {x = spread, y = spread, z = spread}, octaves = oct,
				persistence = pers, lacunarity = 2, flags = "eased"}
		end
		-- seeded per world (ValueNoiseMap does not add the world seed)
		local so = S.crag_seeded == false and 0 or G.seed_offset
		cm = {np(so + 7101, 1800, 2, 0.5), np(so + 7102, 90, 3, 0.45), np(so + 7103, 28, 2, 0.4)}
		crag_maps[1] = cm
	end
	local key = nx * 65536 + nz
	local jm = crag_maps[key]
	if not jm then
		jm = ValueNoiseMap(cm[1], {x = nx, y = nz, z = 1})
		crag_maps[key] = jm
	end
	jm:get_2d_map_flat({x = ex0, y = ez0}, CRJ)
	rotated_noise(cm[2], 0.47, ex0, ez0, nx, nz, CRA)
	rotated_noise(cm[3], 1.09, ex0, ez0, nx, nz, CRS)
	water_distance(nx, nz, H, WS)
	for j = 1, n do
		local h = H[j]
		local e = smoothstep(CR_LO, CR_HI, h - sea)
		if e > 0 and CDW[j] > 3 and band(GEO[j], G.GEO_CONE) == 0 then
			local jag
			if ccrag then
				-- tectonic: young, glacier-carved ranges (from the grid),
				-- varied a little by the regional noise
				jag = crag_at(ex0, ez0, nx, j) * (0.75 + 0.25 * smoothstep(-0.4, 0.4, CRJ[j]))
			else
				jag = smoothstep(-0.2, 0.3, CRJ[j])
			end
			local w = e * jag * smoothstep(3, 18, min(CDW[j], RD[j]))
			if w > 0 then
				local a = 1 - abs(CRA[j]); if a < 0 then a = 0 end
				local s = 1 - abs(CRS[j]); if s < 0 then s = 0 end
				a = a * a * a
				local v = 0.75 * a + 0.45 * s * s * s * s * (0.35 + 0.65 * a)
				H[j] = h + floor(CR_AMP * w * v + 0.5)
			end
		end
	end
end
end

----------------------------------------------------------------------------
-- Mesas and buttes in hot deserts. A slow mask noise picks out patches of
-- the desert, which rise as plateaus, with buttes in front of them. Their
-- height is then stepped by flat-lying beds: hard caprock beds stand as
-- cliffs with a bench on top, soft beds between them weather back to
-- steeper slopes, so the sides climb in ledges and the tops are flat. The
-- mapgen lays the same beds (G.MESA_BEDS) in the rock of these columns, so
-- the bands show in the cliffs. Mesas only raise dry ground, stand back
-- from rivers, washes and lakes, and leave volcanoes alone. "Hot desert"
-- is the game's biome of desert stone: the columns must lie well inside
-- its share of the heat/humidity plane.
----------------------------------------------------------------------------

G.GEO_MESA = 256
-- Bed sequence, bottom to top: {hard (caprock) or not, thickness}.
G.MESA_BEDS = {{false, 4}, {true, 3}, {false, 6}, {true, 2}, {false, 3},
	{true, 5}, {false, 5}, {true, 2}, {false, 4}, {true, 3}}
local MESA = {HEAT = {}, HUM = {}, W = {}, M = {}, T = {}, BU = {}, RISE = {}, SAT = {}, HS = {}, H0 = {}}
-- Per column of the last generate_columns area: how far a mesa raised it
-- (the mapgen takes the biome from the ground before, so a mesa top keeps
-- its desert). Nil when mesas are off.
G.MRISE = S.mesas and {} or nil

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

local MESA_AMP = 46 * S.vscale -- plateau height above the surrounding flats

function MESA.shape(ex0, ez0, nx, nz, H, WS, RD, GEO, sea)
	if not cheat then return end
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
			or (tonumber(CONF.get("altitude_chill")) or 0.06)) / S.vscale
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
	water_distance(nx, nz, H, WS, sea)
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

local function limit_heights(H, n)
	if MAXH > 0 then
		local s, soft = MAXH - 80, 80
		for j = 1, n do
			local h = H[j]
			if h > s then H[j] = min(MAXH, floor(s + soft * (1 - math.exp(-(h - s) / soft)) + 0.5)) end
		end
	end
	if MAXD > 0 then
		for j = 1, n do if H[j] < -MAXD then H[j] = -MAXD end end
	end
end

-- Atolls (volcanoes flagged by pregeneration): the sunken summit becomes a
-- shallow lagoon, ringed by a reef flat awash at sea level with sand islets
-- on it, outside which the reef front drops away steeply. Reef columns are
-- marked GEO_REEF (the mapgen puts sand and coral on them).
G.GEO_REEF = 32
local ATOLL = {}
function ATOLL.within(ex0, ez0, x1, z1)
	local atoll_list = ATOLL.list
	if not atoll_list then
		atoll_list = {}
		ATOLL.list = atoll_list
		for _, v in ipairs(meta.volcanoes or {}) do
			if v.atoll then
				local wx, wz = G.cell_to_world(v.x, v.y)
				local R = min(max(v.r * blocksize * 0.42, 90), 600)
				local a = {x = wx, z = wz, R = R, w = 10 + R * 0.04}
				a.ext = R * 1.15 + a.w + 30
				for k = 1, 4 do a[k] = hrand({x = floor(wx), z = floor(wz)}, 40 + k) * 6.2832 end
				atoll_list[#atoll_list + 1] = a
			end
		end
	end
	local out = {}
	for _, a in ipairs(atoll_list) do
		if a.x + a.ext >= ex0 and a.x - a.ext <= x1 and a.z + a.ext >= ez0 and a.z - a.ext <= z1 then
			out[#out + 1] = a
		end
	end
	return out
end

function ATOLL.shape(a, ex0, ez0, enx, enz, EH, EWS, EGEO, sea)
	local x0 = max(floor(a.x - a.ext), ex0)
	local x1 = min(ceil(a.x + a.ext), ex0 + enx - 1)
	local z0 = max(floor(a.z - a.ext), ez0)
	local z1 = min(ceil(a.z + a.ext), ez0 + enz - 1)
	local R, w = a.R, a.w
	for z = z0, z1 do
		for x = x0, x1 do
			local dx, dz = x - a.x, z - a.z
			local d = sqrt(dx * dx + dz * dz)
			local ang = atan2(dz, dx)
			-- the ring wanders in and out, and is wider in places
			local Rr = R * (1 + 0.08 * sin(3 * ang + a[1]) + 0.05 * sin(7 * ang + a[2]))
			local ww = w * (0.8 + 0.35 * sin(5 * ang + a[3]))
			local j = (z - ez0) * enx + (x - ex0) + 1
			local h = EH[j]
			local target
			if d <= Rr + ww then
				if d >= Rr - ww then
					-- reef flat, with islets where the reef has piled up sand
					local isl = sin(ang * floor(R / 18) + a[4]) + 0.6 * sin(ang * floor(R / 7) + a[1])
					local edge = 1 - abs(d - Rr) / ww
					target = (isl > 0.35 and edge > 0.25) and sea + 1 or sea - 1
				else
					-- lagoon, deepest in the middle
					local t = 1 - d / (Rr - ww)
					target = sea - 3 - floor(6 * t * t * (3 - 2 * t) + 0.5)
				end
				EH[j] = target
				EWS[j] = target - 1 -- (no lakes or rivers: the sea fills it)
				EGEO[j] = bor(EGEO[j], G.GEO_REEF)
			elseif d <= Rr + ww + 30 then
				-- the reef front drops steeply into deep water
				local f = sea - 2 - (d - Rr - ww) * 1.6
				if h > f then
					EH[j] = f
					EWS[j] = f - 1
				end
				EGEO[j] = bor(EGEO[j], G.GEO_REEF)
			end
		end
	end
end

function G.generate_columns(x0, z0, nx, nz, H, WS, MM, nowater)
	if not loaded then load() end
	local M = MARGIN
	local ex0, ez0, enx, enz = x0 - M, z0 - M, nx + 2 * M, nz + 2 * M
	local en = enx * enz
	local sea = S.sea_level
	base_columns(ex0, ez0, enx, enz, EH, EWS, EGEO, ERD, ERW, ECD)
	if S.mesas then
		local H0 = MESA.H0
		for j = 1, en do H0[j] = EH[j] end
	end
	for j = 1, enx * enz do INL[j] = band(EGEO[j], 128) ~= 0 end
	join_streams(enx, enz, EH, EWS, ERD)
	if LAKE_SHORES then lake_shores(ex0, ez0, enx, enz, EH, EWS, ERD, sea) end

	-- Active volcanoes
	local vols = volcanoes()
	for j = 1, en do ELAVA[j] = false end
	local x1, z1 = ex0 + enx - 1, ez0 + enz - 1
	for k = 1, #vols do
		local v = vols[k]
		local e = v.ext
		if v.x + e >= ex0 and v.x - e <= x1 and v.z + e >= ez0 and v.z - e <= z1 then
			shape_volcano(v, ex0, ez0, enx, enz, EH, EWS, EGEO, ELAVA, ERD, sea)
		end
	end

	if cheat then dry_streams(ex0, ez0, enx, enz, EH, EWS, ERD, ERW, sea, EGEO) end
	-- canyon walls (canyon river columns next to higher ground)
	for j = 1, en do CANC[j] = false end
	do
		local nc = 0
		CD_CUR = ECD
		for z = 1, enz - 2 do
			local r = z * enx
			for x = 1, enx - 2 do
				local j = r + x + 1
				if ECD[j] > 1 and floor(EWS[j]) > EH[j] then
					local edge = false
					for _, k in ipairs({j - 1, j + 1, j - enx, j + enx}) do
						if not (ECD[k] > 1) then edge = true end
					end
					if edge then nc = nc + 1; CSRC[nc] = j end
				end
			end
		end
		if nc > 0 then
			carve_walls(ex0, ez0, enx, enz, EH, EWS, ERD, CSRC, nc, true)
			-- flared, uneven walls along the side slots
			local ns = 0
			for j = 1, en do
				if CANC[j] then ns = ns + 1; SLOT[ns] = j end
			end
			if ns > 0 then carve_walls(ex0, ez0, enx, enz, EH, EWS, ERD, SLOT, ns, false) end
		end
	end
	contain_water(enx, enz, EH, EWS, sea, ERD)
	relax_streams(ex0, ez0, enx, enz, EH, EWS, ERD, ECD, sea)
	if S.lava_creeks then
		for k = 1, #vols do
			local v = vols[k]
			if v.lava_creeks and v.x + v.R >= ex0 and v.x - v.R <= x1
					and v.z + v.R >= ez0 and v.z - v.R <= z1 then
				lava_creeks(v, ex0, ez0, enx, enz, EH, EWS, ELAVA)
			end
		end
	end
	drain_streams(enx, enz, EH, EWS, ERD, sea)
	if CR_AMP > 0 then crags(ex0, ez0, enx, enz, EH, EWS, ERD, EGEO, sea) end
	if S.mesas then
		for j = 1, en do MESA.RISE[j] = 0 end
		MESA.shape(ex0, ez0, enx, enz, EH, EWS, ERD, EGEO, sea)
	end
	for _, a in ipairs(ATOLL.within(ex0, ez0, x1, z1)) do
		ATOLL.shape(a, ex0, ez0, enx, enz, EH, EWS, EGEO, sea)
	end
	if MAXH > 0 or MAXD > 0 then limit_heights(EH, en) end

	-- copy the requested area out
	local GEO, LAVA, RD, RW = G.GEO, G.LAVA, G.RD, G.RW
	local MR, ER = G.MRISE, MESA.RISE
	local hmin, hmax, wmax = 1e9, -1e9, -1e9
	local j = 0
	for z = 0, nz - 1 do
		local e = (z + M) * enx + M
		for x = 1, nx do
			j = j + 1
			local ei = e + x
			local h, w = EH[ei], EWS[ei]
			H[j], GEO[j], LAVA[j], RD[j], RW[j] = h, EGEO[ei], ELAVA[ei], ERD[ei], ERW[ei]
			if MR then MR[j] = ER[ei] end
			if w > h and (w > sea or INL[ei]) then -- lakes and rivers; the sea is filled by the mapgen
				if w > wmax then wmax = w end
				WS[j] = w
			else
				WS[j] = nowater
			end
			if MM then MM[j] = smoothstep(60, 260, h - sea) end
			if h < hmin then hmin = h end
			if h > hmax then hmax = h end
		end
	end
	return hmin, hmax, wmax
end

return G
