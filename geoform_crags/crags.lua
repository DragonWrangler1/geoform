-- geoform_crags/crags.lua: jagged summits on high ground. Ridged noise
-- (1 - |n|, sharpened) is added on top of the columns: knife-edge aretes
-- ~90 nodes apart, and spires ~30 apart standing mostly on those crests.
-- Where they stand comes from the grid's crag map (young, glacier-carved
-- ranges), varied a little by a slow regional noise (or, in a grid without
-- the map, from that noise alone). Crags fade out towards rivers, dry
-- stream beds, lakes and volcano cones, and they only ever raise dry
-- ground (so no water can spill out). Returns make(G, amount), which
-- builds the stream pass ("relief" stage) for one copy of the world grid.

local floor, min, abs = math.floor, math.min, math.abs
local band = bit.band

local function smoothstep(a, b, x)
	local t = (x - a) / (b - a)
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	return t * t * (3 - 2 * t)
end

return function(G, amount)
	local VS = G.vscale
	local CR_AMP = 70 * VS * amount     -- tallest crag, nodes
	local CR_LO, CR_HI = 170 * VS, 400 * VS -- fade in over this height above sea
	local blocksize = G.blocksize
	local rotated_noise = G.rotated_noise
	local X, Z = G.grid_size()
	local ccrag = G.cell_map("crag", 1, false)

	-- Crag potential at column j of an area starting at ex0, ez0 (nx wide),
	-- interpolated between grid points.
	local function crag_at(ex0, ez0, nx, j)
		local x = ex0 + (j - 1) % nx
		local z = ez0 + floor((j - 1) / nx)
		local map_offset = G.map_offset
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


	local crag_maps = {}
	local CRJ, CRA, CRS = {}, {}, {}
	local function crags(ex0, ez0, nx, nz, H, WS, RD, GEO, sea)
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
			local so = G.seed_offset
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
		local CDW = G.water_distance(nx, nz, H, WS)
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

	return function(ctx)
		crags(ctx.x0, ctx.z0, ctx.nx, ctx.nz, ctx.H, ctx.WS, ctx.RD, ctx.GEO, ctx.sea)
	end
end
