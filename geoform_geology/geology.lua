-- geoform_geology/geology.lua
-- Bedrock from the plate history (runs in the mapgen threads).
--
-- Pregeneration stores a rock province per grid cell (the 'rock' map, see
-- pregenerate.lua): low 3 bits the province, high 5 bits its strength.
-- Here each province becomes a layered bedrock and its own ore veins:
--   basin        flat-lying sandstone beds with coal seams
--   young belt   folded, dipping beds; iron, copper and tin veins
--   old belt     steep slabs of the deep crust brought up by erosion;
--                gold, and deeper mese and diamond
--   rift         tilted fault blocks; copper and obsidian
--   volcanic     (the mapgen's volcanic rock) gold, obsidian, mese
-- Rock types a game does not have are left as the biome's stone. Rocks
-- that belong to a biome (sandstone, desert stone and desert sandstone,
-- silver sandstone) are only bedded under that biome.

local floor, sin, cos, min = math.floor, math.sin, math.cos, math.min

local R = {}

R.BASIN, R.YOUNG, R.OLD, R.RIFT, R.VOLCANIC, R.OCEAN = 1, 2, 3, 4, 5, 6

local SEAM = -1 -- palette marker: a coal seam where the column has one

function R.new(T, resolve, c_stone, c_volcanic, seedf, stones, tops, fills)
	if not T.has_rock() then return nil end
	local SEA = T.sea

	local function first(list)
		for _, n in ipairs(list) do
			local c = resolve(n)
			if c then return c end
		end
	end
	local c_dstone_biome = resolve("mapgen_desert_stone")
	local c_sand1 = first({"default:sandstone", "mcl_core:sandstone"})
	local c_sand2 = first({"default:desert_sandstone", "mcl_core:redsandstone"})
	local c_sand3 = first({"default:silver_sandstone"})
	local c_dstone = first({"default:desert_stone", "mcl_core:granite"})
	local c_granite = first({"mcl_core:granite", "technic:granite", "default:desert_stone"})
	local c_diorite = first({"mcl_core:diorite", "technic:marble"})
	local c_andesite = first({"mcl_core:andesite", "default:desert_stone"})
	local c_obsidian = first({"default:obsidian", "mcl_core:obsidian"})
	local c_coal = first({"default:stone_with_coal", "mcl_core:stone_with_coal"})
	local c_iron = first({"default:stone_with_iron", "mcl_core:stone_with_iron"})
	local c_copper = first({"default:stone_with_copper", "mcl_copper:stone_with_copper"})
	local c_tin = first({"default:stone_with_tin"})
	local c_gold = first({"default:stone_with_gold", "mcl_core:stone_with_gold"})
	local c_mese = first({"default:stone_with_mese", "mcl_core:stone_with_redstone"})
	local c_diamond = first({"default:stone_with_diamond", "mcl_core:stone_with_diamond"})
	local c_lapis = first({"mcl_core:stone_with_lapis"})

	-- Biome rocks: a bed of one is only laid where the biome's own stone is
	-- of the same family (desert sandstone under desert stone, and so on);
	-- elsewhere that bed is the biome's stone.
	local FAMILY = {}
	for name, fam in pairs({
		["default:sandstone"] = "sand", ["mcl_core:sandstone"] = "sand",
		["default:desert_sandstone"] = "desert", ["default:desert_stone"] = "desert",
		["mcl_core:redsandstone"] = "desert",
		["default:silver_sandstone"] = "silver",
	}) do
		local c = resolve(name)
		if c then FAMILY[c] = fam end
	end
	-- A biome is of a family by its stone, or by the sand on top of
	-- ordinary stone (Minetest Game's cold desert: silver sand over stone).
	local SANDFAM = {}
	for name, fam in pairs({
		["default:silver_sand"] = "silver",
		["default:desert_sand"] = "desert", ["mcl_core:redsand"] = "desert",
	}) do
		local c = resolve(name)
		if c then SANDFAM[c] = fam end
	end

	-- Rock that veins may replace.
	local HOST = {[c_stone] = true}
	for _, c in ipairs({c_sand1, c_sand2, c_sand3, c_dstone, c_granite,
			c_diorite, c_andesite, c_volcanic, c_dstone_biome}) do
		if c then HOST[c] = true end
	end

	-- Bed sequences, bottom to top: {rock, thickness}. "base" is the
	-- biome's own stone; nil rocks (missing in the game) become base too.
	local SEQ = {
		[R.BASIN] = {{"base", 6}, {"sand1", 4}, {"base", 3}, {"seam", 1},
			{"base", 2}, {"sand2", 5}, {"base", 2}, {"sand3", 3}},
		[R.YOUNG] = {{"base", 7}, {"sand1", 2}, {"base", 5}, {"dstone", 3},
			{"base", 4}, {"andesite", 3}},
		[R.OLD] = {{"base", 5}, {"granite", 6}, {"base", 3}, {"diorite", 3},
			{"base", 2}, {"dstone", 2}},
		[R.RIFT] = {{"base", 5}, {"sand2", 3}, {"base", 4}, {"sand1", 3}},
	}
	local ROCK = {sand1 = c_sand1, sand2 = c_sand2, sand3 = c_sand3,
		dstone = c_dstone, granite = c_granite, diorite = c_diorite,
		andesite = c_andesite, seam = c_coal and SEAM or nil}

	local G = {}

	-- Palettes per biome (index into the mapgen's biome list), province and
	-- seam: one entry per node of the repeating sequence, so a bed is one
	-- table lookup. Built up front for every biome, so the mapgen's fill
	-- loop never builds tables or branches: G.PAL[biome][prov * 2 + (coal
	-- seam here ? 1 : 0)] is always a palette (a single entry, the stone,
	-- where nothing is layered).
	G.PAL, G.PLEN = {}, {}
	G.MPAL, G.MPLEN = {}, {}
	for bi, stone in ipairs(stones) do
		local fam = FAMILY[stone]
		if not fam and stone == c_stone then
			fam = SANDFAM[fills and fills[bi]] or SANDFAM[tops and tops[bi]]
		end
		local byp, byl = {}, {}
		-- only ordinary rock is layered (not, say, an ice sheet)
		local layered = stone == c_stone or stone == c_dstone_biome
		for prov = 0, 7 do
			for coal = 0, 1 do
				local seq = layered and SEQ[prov]
				local p = {}
				if seq then
					for _, b in ipairs(seq) do
						local name = b[1]
						-- a biome's sandstone beds are its own kind
						if name == "sand1" or name == "sand2" or name == "sand3" then
							name = fam == "desert" and "sand2" or fam == "silver" and "sand3"
								or name
						end
						local c = name ~= "base" and ROCK[name] or stone
						if c ~= SEAM and FAMILY[c] and FAMILY[c] ~= fam then c = stone end
						if c == SEAM then c = coal == 1 and c_coal or stone end
						for _ = 1, b[2] do p[#p + 1] = c end
					end
				else
					p[1] = stone
				end
				byp[prov * 2 + coal], byl[prov * 2 + coal] = p, #p
			end
		end
		G.PAL[bi], G.PLEN[bi] = byp, byl
		-- Mesa country (see grid.lua): flat beds of desert stone (the hard
		-- caprock) and desert sandstone, as thick as the steps the mesas
		-- weather into, with no offset so they line up with the steps.
		if fam == "desert" and stone == c_dstone_biome and T.MESA_BEDS then
			local p = {}
			for _, b in ipairs(T.MESA_BEDS) do
				local c = b[1] and stone or c_sand2 or stone
				for _ = 1, b[2] do p[#p + 1] = c end
			end
			G.MPAL[bi], G.MPLEN[bi] = p, #p
		end
	end

	local function hash2(x, z, k)
		local v = sin(x * 12.9898 + z * 78.233 + k * 37.719 + seedf) * 43758.5453
		return v - floor(v)
	end
	local function hash3(x, y, z, k)
		local v = sin(x * 12.9898 + y * 53.417 + z * 78.233 + k * 37.719 + seedf) * 43758.5453
		return v - floor(v)
	end

	-- Per column of an nx*nz area at x0,z0 (x fastest): palette key (see
	-- G.PAL) and bed offset.
	function G.prepare(x0, z0, nx, nz, PROV, OFF)
		local j = 0
		for z = z0, z0 + nz - 1 do
			for x = x0, x0 + nx - 1 do
				j = j + 1
				local prov = T.rock_at(x, z) % 8
				local off = 0
				if prov >= 1 and prov <= 4 then
					-- regional strike, smooth over the whole world
					local th = 1.1 * sin(x * 0.00071 + 0.5) + 0.9 * cos(z * 0.00083)
					local cs, sn = cos(th), sin(th)
					local u, v = x * cs + z * sn, z * cs - x * sn
					if prov == R.BASIN then
						-- nearly flat, gently warped
						off = 1.5 * sin(x * 0.011 + 0.8 * sin(z * 0.013)) + 1.5 * sin(z * 0.009)
					elseif prov == R.YOUNG then
						-- folds across the strike, beds dipping ~15 degrees
						off = 10 * sin(u * 0.06 + 0.6 * sin(v * 0.02)) + 0.28 * u
					elseif prov == R.OLD then
						-- steep foliation, gently bent
						off = 1.6 * u + 6 * sin(v * 0.03)
					else
						-- tilted fault blocks 48 nodes wide
						off = 0.35 * (u % 48) + 9 * floor(u / 48)
					end
				end
				local coal = hash2(floor(x / 12), floor(z / 12), 5) < 0.55 and 1 or 0
				PROV[j], OFF[j] = prov * 2 + coal, floor(off)
			end
		end
	end

	-- Ore veins per province: {ore, chance per 16^3 cell, highest y
	-- (relative to sea level), vein length}. Chances grow with the
	-- province's strength.
	local VEINS = {
		[R.BASIN] = {{c_coal, 0.30, 60, 10}, {c_iron, 0.10, 10, 6}},
		[R.YOUNG] = {{c_iron, 0.35, 40, 10}, {c_copper, 0.30, 20, 9},
			{c_tin, 0.20, 0, 8}, {c_gold, 0.06, -48, 6}},
		[R.OLD] = {{c_iron, 0.25, 20, 9}, {c_gold, 0.22, -16, 7},
			{c_lapis, 0.12, -24, 6}, {c_mese, 0.08, -96, 5}, {c_diamond, 0.05, -128, 4}},
		[R.RIFT] = {{c_copper, 0.40, 40, 10}, {c_obsidian, 0.20, 60, 6}},
		[R.VOLCANIC] = {{c_obsidian, 0.15, 80, 7}, {c_gold, 0.10, -24, 6},
			{c_mese, 0.04, -64, 4}},
	}
	for prov, list in pairs(VEINS) do
		local kept = {}
		for _, v in ipairs(list) do
			if v[1] then kept[#kept + 1] = v end
		end
		VEINS[prov] = kept
	end

	local CELL, REACH = 16, 12
	local DX = {1, -1, 0, 0, 0, 0}
	local DY = {0, 0, 1, -1, 0, 0}
	local DZ = {0, 0, 0, 0, 1, -1}

	-- Stamp the veins that reach into minp..maxp (only into host rock, so
	-- soil, water, air and caves are left alone). Each vein is a random
	-- walk seeded by its cell, so neighbouring chunks draw the same vein.
	function G.veins(data, emin, ystride, zstride, minp, maxp, ytop)
		local ymax = min(maxp.y, ytop)
		if ymax < minp.y then return end
		local n = 0
		for cz = floor((minp.z - REACH) / CELL), floor((maxp.z + REACH) / CELL) do
			for cx = floor((minp.x - REACH) / CELL), floor((maxp.x + REACH) / CELL) do
				local r = T.rock_at(cx * CELL + 8, cz * CELL + 8)
				local list = VEINS[r % 8]
				if list and #list > 0 then
					local strength = 0.5 + floor(r / 8) / 31
					for cy = floor((minp.y - REACH) / CELL), floor((ymax + REACH) / CELL) do
						for k = 1, #list do
							local vein = list[k]
							if hash3(cx, cy, cz, k) < vein[2] * strength then
								local x = cx * CELL + floor(hash3(cx, cy, cz, k + 10) * CELL)
								local y = cy * CELL + floor(hash3(cx, cy, cz, k + 20) * CELL)
								local z = cz * CELL + floor(hash3(cx, cy, cz, k + 30) * CELL)
								if y <= SEA + vein[3] then
									local ore = vein[1]
									for s = 1, vein[4] do
										if x >= minp.x and x <= maxp.x and y >= minp.y and y <= maxp.y
												and z >= minp.z and z <= maxp.z then
											local vi = (z - emin.z) * zstride + (y - emin.y) * ystride
												+ (x - emin.x) + 1
											if HOST[data[vi]] then data[vi] = ore; n = n + 1 end
										end
										local d = 1 + floor(hash3(x, y, z, s) * 6)
										x, y, z = x + DX[d], y + DY[d], z + DZ[d]
									end
								end
							end
						end
					end
				end
			end
		end
		return n
	end

	return G
end

return R
