-- Trees for the biome palette, built as schematic tables.
--
-- Each species has a few forms, each in a few variants (fixed seeds, so
-- the set is always the same). The biome palette uses the files they make,
-- schematics/<species>_<form>_<n>.mts; T.export() writes them again after
-- a change here.
--
-- jungle
--   emergent    giants rising above the canopy: a 2x2 trunk on buttress
--               roots, bare to the top, then thick limbs holding flat
--               leaf pads (an umbrella crown)
--   canopy      the main forest layer: a leaning or kinked trunk with
--               branches climbing to rounded leaf clumps
--   understory  short, bushy trees with leaves trailing down
--   stilt       swamp trees standing on arched roots in the shallows
-- aspen
--   tall        a straight trunk with a narrow, columnar crown
--   young       the same, smaller
-- birch (aspen wood and leaves, the game's only pale bark)
--   clump       two or three slender stems leaning apart from one base,
--               with weeping crowns
--   single      one slender, slightly bent stem with a weeping crown
-- acacia
--   umbrella    a short trunk forking into limbs that hold flat, layered
--               pads at one height
--   wide        a low, leaning trunk under one broad flat crown
-- apple
--   broad       a short trunk under a broad, round crown, like an orchard
--               tree
--   tall        a forest tree: a taller trunk, a higher, narrower crown
--   young       a small tree, a ball of leaves on a short trunk
--   old         a gnarled tree standing alone: a 2x2 trunk and heavy
--               limbs reaching far out, one of them dead
--   (apples hang among the outer leaves, most on the underside)
-- pine
--   spruce      a tall cone of drooping tiers on whorls of branches
--   snowy       the same with snow lying on the tiers
--   scots       a tall bare trunk with a flat, irregular crown at the top
--   small       a young, dense cone
--   old         old-growth spruce, up to 40 nodes: a 2x2 trunk on root
--               flares, bare and stubbed low down, then a long cone of
--               drooping tiers on whorls of eight boughs
--   oldsnowy    the same with snow on the tiers
--
-- Wood runs through every clump of leaves so no leaf is out of reach of
-- leaf decay. Every schematic has two rows below the ground: place it
-- with place_offset_y = -2 and place_center_x, place_center_z.

local T = {}

local BELOW = 2 -- rows under the surface
local JUNGLE = {wood = "default:jungletree", leaf = "default:jungleleaves"}
local ASPEN = {wood = "default:aspen_tree", leaf = "default:aspen_leaves"}
local ACACIA = {wood = "default:acacia_tree", leaf = "default:acacia_leaves"}
local PINE = {wood = "default:pine_tree", leaf = "default:pine_needles", snow = "default:snow"}
local APPLE = {wood = "default:tree", leaf = "default:leaves", fruit = "default:apple"}
local pi = math.pi

-- A sparse 3D grid that turns into a schematic table.
local function grid(N)
	local g = {cells = {}, x0 = 0, x1 = 0, y0 = 0, y1 = 0, z0 = 0, z1 = 0}
	local function key(x, y, z) return (x + 512) * 1048576 + (y + 512) * 1024 + (z + 512) end
	function g.set(x, y, z, kind, p2)
		x, y, z = math.floor(x + 0.5), math.floor(y + 0.5), math.floor(z + 0.5)
		local k = key(x, y, z)
		local c = g.cells[k]
		-- wood wins over leaves, and both over snow
		if c and c.kind == "wood" and kind ~= "wood" then return end
		if c and (c.kind == "leaf" or c.kind == "fruit") and kind == "snow" then return end
		g.cells[k] = {x = x, y = y, z = z, kind = kind, p2 = p2 or 0}
		if x < g.x0 then g.x0 = x end; if x > g.x1 then g.x1 = x end
		if y < g.y0 then g.y0 = y end; if y > g.y1 then g.y1 = y end
		if z < g.z0 then g.z0 = z end; if z > g.z1 then g.z1 = z end
	end
	function g.get(x, y, z) return g.cells[key(x, y, z)] end
	function g.schematic()
		-- symmetric in x and z around the trunk so place_center_* lines it up
		local rx = math.max(-g.x0, g.x1 + 1)
		local rz = math.max(-g.z0, g.z1 + 1)
		local sx, sz = rx * 2, rz * 2
		local sy = g.y1 - g.y0 + 1
		local air = {name = "air", prob = 0}
		local data = {}
		for z = 0, sz - 1 do
			for y = 0, sy - 1 do
				for x = 0, sx - 1 do
					local c = g.get(x - rx, y + g.y0, z - rz)
					local i = z * sy * sx + y * sx + x + 1
					if not c then
						data[i] = air
					elseif c.kind == "wood" then
						data[i] = {name = N.wood, param2 = c.p2, force_place = true}
					elseif c.kind == "fruit" then
						data[i] = {name = N.fruit}
					elseif c.kind == "snow" then
						data[i] = {name = N.snow or "default:snow"}
					else
						data[i] = {name = N.leaf}
					end
				end
			end
		end
		return {size = {x = sx, y = sy, z = sz}, data = data}
	end
	return g
end

-- facedir of a log lying along a direction
local function log_p2(dx, dy, dz)
	local ax, ay, az = math.abs(dx), math.abs(dy), math.abs(dz)
	if ay >= ax and ay >= az then return 0 end
	if ax >= az then return 12 end
	return 4
end

-- a line of wood from a to b, w nodes thick (1 or 2)
local function limb(g, x0, y0, z0, x1, y1, z1, w)
	local dx, dy, dz = x1 - x0, y1 - y0, z1 - z0
	local n = math.max(1, math.ceil(math.max(math.abs(dx), math.abs(dy), math.abs(dz))))
	local p2 = log_p2(dx, dy, dz)
	local function put(x, y, z)
		g.set(x, y, z, "wood", p2)
		if w and w > 1 then
			g.set(x + 1, y, z, "wood", p2); g.set(x, y, z + 1, "wood", p2)
			g.set(x + 1, y, z + 1, "wood", p2)
		end
	end
	local r = math.floor
	local px, py, pz
	for i = 0, n do
		local t = i / n
		local x, y, z = r(x0 + dx * t + 0.5), r(y0 + dy * t + 0.5), r(z0 + dz * t + 0.5)
		-- step one axis at a time so the wood stays joined face to face
		if px then
			if x ~= px then px = x; put(px, py, pz) end
			if z ~= pz then pz = z; put(px, py, pz) end
			if y ~= py then py = y; put(px, py, pz) end
		else
			px, py, pz = x, y, z
			put(x, y, z)
		end
	end
end

-- an ellipsoid of leaves (rh across, rv up and down) with wood spokes in
-- it, ragged at the edge
local function clump(g, r, cx, cy, cz, rh, rv)
	local ih, iv = math.ceil(rh), math.ceil(rv)
	for x = -ih, ih do
		for y = -iv, iv do
			for z = -ih, ih do
				local d = (x * x + z * z) / (rh * rh) + (y * y) / (rv * rv)
				if d <= 1 and (d < 0.6 or r:next(0, 99) < 70) then
					g.set(cx + x, cy + y, cz + z, "leaf")
				end
			end
		end
	end
	-- (under a pad one leaf thick, so the wood does not show on top)
	local wy = rv < 1 and cy - 1 or cy
	local s = math.floor(rh) - 2
	for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
		if s >= 1 then limb(g, cx, wy, cz, cx + d[1] * s, wy, cz + d[2] * s) end
	end
	-- and to the corners of wide clumps
	local t = math.floor(rh * 0.7) - 1
	for _, d in ipairs({{1, 1}, {-1, 1}, {1, -1}, {-1, -1}}) do
		if rh >= 3 and t >= 1 then limb(g, cx, wy, cz, cx + d[1] * t, wy, cz + d[2] * t) end
	end
	g.set(cx, wy, cz, "wood")
end

-- strands of leaves hanging from the underside of the crown
local function drapes(g, r, share, maxlen)
	local under = {}
	for _, c in pairs(g.cells) do
		if c.kind == "leaf" and not g.get(c.x, c.y - 1, c.z) then
			under[#under + 1] = c
		end
	end
	for _, c in ipairs(under) do
		if r:next(0, 99) < share then
			for i = 1, r:next(1, maxlen) do
				if g.get(c.x, c.y - i, c.z) or c.y - i <= 1 then break end
				g.set(c.x, c.y - i, c.z, "leaf")
			end
		end
	end
end

-- buttress roots: fins running out from a 2x2 trunk, sinking into the ground
local function buttresses(g, r, n, reach, height)
	local dirs = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {-1, 1}, {1, -1}, {-1, -1}}
	for i = 1, n do
		local d = dirs[((i * 3 + r:next(0, 7)) % 8) + 1]
		local len = r:next(reach - 1, reach + 1)
		-- start from the trunk side the fin faces
		local sx = d[1] > 0 and 1 or 0
		local sz = d[2] > 0 and 1 or 0
		for s = 1, len do
			local h = math.floor(height * (1 - s / (len + 1)) + 0.5)
			local x, z = sx + d[1] * s, sz + d[2] * s
			for y = -BELOW, h do g.set(x, y, z, "wood") end
		end
	end
end

local function emergent(seed)
	local r = PcgRandom(seed)
	local g = grid(JUNGLE)
	local h = r:next(17, 22)
	limb(g, 0, -BELOW, 0, 0, h, 0, 2)
	buttresses(g, r, r:next(4, 6), r:next(3, 4), r:next(3, 5))
	-- a stub or two of broken branch on the bare trunk
	for _ = 1, r:next(0, 2) do
		local y = r:next(math.floor(h * 0.4), math.floor(h * 0.7))
		local a = r:next(0, 3) * math.pi / 2
		limb(g, 0, y, 0, math.floor(math.cos(a) * 3 + 0.5), y + 1, math.floor(math.sin(a) * 3 + 0.5))
	end
	-- limbs fanning out to flat pads
	local n = r:next(4, 6)
	local a0 = r:next(0, 359) * math.pi / 180
	for i = 1, n do
		local a = a0 + (i - 1) * 2 * math.pi / n + (r:next(-20, 20) * math.pi / 180)
		local len = r:next(4, 7)
		local up = r:next(2, 4)
		local y0 = h - r:next(1, 3)
		local ex, ez = 0.5 + math.cos(a) * len, 0.5 + math.sin(a) * len
		limb(g, 0.5, y0, 0.5, ex, y0 + up, ez, 1)
		clump(g, r, ex, y0 + up + 1, ez, r:next(30, 42) / 10, r:next(14, 19) / 10)
	end
	clump(g, r, 0.5, h + 2, 0.5, r:next(30, 40) / 10, 1.6)
	drapes(g, r, 30, 4)
	return g.schematic()
end

local function canopy(seed)
	local r = PcgRandom(seed)
	local g = grid(JUNGLE)
	local h = r:next(9, 13)
	local thick = r:next(0, 2) == 0 and 2 or 1
	-- a lean or a kink part way up
	local kx, kz = r:next(-2, 2), r:next(-2, 2)
	local ky = r:next(math.floor(h * 0.4), math.floor(h * 0.6))
	limb(g, 0, -BELOW, 0, 0, ky, 0, thick)
	limb(g, 0, ky, 0, kx, h, kz, thick)
	if thick == 2 then buttresses(g, r, r:next(3, 4), 2, 2) end
	for i = 1, r:next(2, 4) do
		local a = r:next(0, 359) * math.pi / 180
		local len = r:next(3, 5)
		local t = r:next(55, 85) / 100
		local bx, by, bz = kx * t, math.floor(h * t), kz * t
		local ex, ez = bx + math.cos(a) * len, bz + math.sin(a) * len
		limb(g, bx, by, bz, ex, by + r:next(1, 3), ez)
		clump(g, r, ex, by + 3, ez, r:next(24, 32) / 10, r:next(13, 17) / 10)
	end
	clump(g, r, kx, h + 1, kz, r:next(30, 38) / 10, r:next(15, 19) / 10)
	drapes(g, r, 35, 4)
	return g.schematic()
end

local function understory(seed)
	local r = PcgRandom(seed)
	local g = grid(JUNGLE)
	local h = r:next(3, 5)
	local kx, kz = r:next(-1, 1), r:next(-1, 1)
	limb(g, 0, -BELOW, 0, 0, 1, 0)
	limb(g, 0, 1, 0, kx, h, kz)
	clump(g, r, kx, h + 1, kz, r:next(22, 28) / 10, r:next(14, 18) / 10)
	if r:next(0, 1) == 1 then
		local a = r:next(0, 359) * math.pi / 180
		local ex, ez = math.cos(a) * 2, math.sin(a) * 2
		limb(g, 0, 2, 0, ex, h - 1, ez)
		clump(g, r, ex, h, ez, 1.8, 1.3)
	end
	drapes(g, r, 35, 2)
	return g.schematic()
end

local function stilt(seed)
	local r = PcgRandom(seed)
	local g = grid(JUNGLE)
	local lift = r:next(3, 4)          -- where the roots meet the trunk
	local h = lift + r:next(5, 8)
	limb(g, 0, lift, 0, 0, h, 0)
	local n = r:next(4, 6)
	local a0 = r:next(0, 359) * math.pi / 180
	for i = 1, n do
		local a = a0 + (i - 1) * 2 * math.pi / n
		local reach = r:next(25, 35) / 10
		local mx, mz = math.cos(a) * reach * 0.6, math.sin(a) * reach * 0.6
		local ex, ez = math.cos(a) * reach, math.sin(a) * reach
		-- arch: out and down from the trunk, then straight into the ground
		limb(g, 0, lift, 0, mx, lift - 1, mz)
		limb(g, mx, lift - 1, mz, ex, 1, ez)
		limb(g, ex, 1, ez, ex, -BELOW, ez)
	end
	for _ = 1, r:next(1, 2) do
		local a = r:next(0, 359) * math.pi / 180
		local ex, ez = math.cos(a) * 3, math.sin(a) * 3
		limb(g, 0, h - 2, 0, ex, h, ez)
		clump(g, r, ex, h + 1, ez, 2.2, 1.5)
	end
	clump(g, r, 0, h + 1, 0, r:next(26, 32) / 10, r:next(16, 20) / 10)
	drapes(g, r, 20, 2)
	return g.schematic()
end

-- Aspen ---------------------------------------------------------------

-- a column of leaves around a trunk from y0 to y1, widest a little below
-- the middle
local function column(g, r, x, z, y0, y1, rmax)
	for y = y0, y1 do
		local t = (y - y0 + 1) / (y1 - y0 + 2)
		local rad = rmax * math.sin(pi * t ^ 0.8) ^ 0.7
		local ir = math.ceil(rad)
		for dx = -ir, ir do
			for dz = -ir, ir do
				local d = (dx * dx + dz * dz) / (rad * rad + 0.01)
				if d <= 1 and (d < 0.5 or r:next(0, 99) < 65) then
					g.set(x + dx, y, z + dz, "leaf")
				end
			end
		end
	end
	g.set(x, y1 + 1, z, "leaf")
end

local function aspen(seed, young)
	local r = PcgRandom(seed)
	local g = grid(ASPEN)
	local h = young and r:next(5, 7) or r:next(10, 14)
	limb(g, 0, -BELOW, 0, 0, h, 0)
	local c0 = math.floor(h * (young and 0.35 or r:next(42, 55) / 100))
	column(g, r, 0, 0, c0, h + 1, young and r:next(13, 16) / 10 or r:next(18, 24) / 10)
	-- a few short twigs poking out of the column
	for _ = 1, young and 0 or r:next(2, 4) do
		local y = r:next(c0 + 1, h - 1)
		local a = r:next(0, 7) * pi / 4
		local ex, ez = math.cos(a) * 2, math.sin(a) * 2
		limb(g, 0, y, 0, ex, y + 1, ez)
		g.set(ex, y + 2, ez, "leaf")
	end
	-- a dead stub low on the trunk
	if not young and r:next(0, 1) == 1 then
		local a = r:next(0, 3) * pi / 2
		limb(g, 0, c0 - 2, 0, math.cos(a), c0 - 2, math.sin(a))
	end
	return g.schematic()
end

-- Birch ---------------------------------------------------------------

-- one slender stem from the base to (tx, h, tz), bending on the way up,
-- with a weeping crown on its upper part
local function birch_stem(g, r, tx, tz, h)
	local mx, mz = tx * 0.35 + r:next(-5, 5) / 10, tz * 0.35 + r:next(-5, 5) / 10
	local my = math.floor(h * 0.45)
	limb(g, 0, 1, 0, mx, my, mz)
	limb(g, mx, my, mz, tx, h, tz)
	-- the crown: small clumps on short twigs up the top half, apart
	local c0 = math.floor(h * 0.55)
	local function at(y)
		if y <= my then return mx * y / my, mz * y / my end
		local f = (y - my) / math.max(1, h - my)
		return mx + (tx - mx) * f, mz + (tz - mz) * f
	end
	local a = r:next(0, 359) * pi / 180
	for y = c0, h - 1, 2 do
		a = a + r:next(100, 160) * pi / 180
		local x, z = at(y)
		local len = r:next(10, 20) / 10
		local ex, ez = x + math.cos(a) * len, z + math.sin(a) * len
		limb(g, x, y, z, ex, y + 1, ez)
		clump(g, r, ex, y + 1, ez, r:next(16, 22) / 10, 1.2)
	end
	clump(g, r, tx, h + 1, tz, 1.5, 1.3)
end

local function birch(seed, stems)
	local r = PcgRandom(seed)
	local g = grid(ASPEN)
	limb(g, 0, -BELOW, 0, 0, 1, 0)
	local a0 = r:next(0, 359) * pi / 180
	for i = 1, stems do
		local a = a0 + (i - 1) * 2 * pi / stems + r:next(-25, 25) * pi / 180
		local lean = stems == 1 and r:next(5, 15) / 10 or r:next(18, 30) / 10
		birch_stem(g, r, math.cos(a) * lean, math.sin(a) * lean, r:next(10, 14))
	end
	drapes(g, r, 45, 3)
	return g.schematic()
end

-- Acacia --------------------------------------------------------------

local function umbrella(seed)
	local r = PcgRandom(seed)
	local g = grid(ACACIA)
	local h0 = r:next(2, 4)
	local top = h0 + r:next(4, 6) -- the height of the crown
	local lx, lz = r:next(-1, 1), r:next(-1, 1)
	limb(g, 0, -BELOW, 0, lx, h0, lz)
	local n = r:next(2, 4)
	local a0 = r:next(0, 359) * pi / 180
	for i = 1, n do
		local a = a0 + (i - 1) * 2 * pi / n + r:next(-25, 25) * pi / 180
		local reach = r:next(30, 50) / 10
		local ex, ez = lx + math.cos(a) * reach, lz + math.sin(a) * reach
		local ey = top - r:next(0, 1)
		-- out first, then up to the pad
		local mx, mz = lx + math.cos(a) * reach * 0.6, lz + math.sin(a) * reach * 0.6
		limb(g, lx, h0, lz, mx, h0 + math.floor((ey - h0) * 0.5), mz)
		limb(g, mx, h0 + math.floor((ey - h0) * 0.5), mz, ex, ey, ez)
		clump(g, r, ex, ey + 1, ez, r:next(25, 35) / 10, 0.9)
		-- a smaller second layer on top
		if r:next(0, 1) == 1 then clump(g, r, ex, ey + 2, ez, r:next(13, 18) / 10, 0.9) end
	end
	return g.schematic()
end

local function wide(seed)
	local r = PcgRandom(seed)
	local g = grid(ACACIA)
	local a = r:next(0, 359) * pi / 180
	local lean = r:next(20, 30) / 10
	local h = r:next(4, 6)
	local tx, tz = math.cos(a) * lean, math.sin(a) * lean
	limb(g, 0, -BELOW, 0, 0, 1, 0)
	limb(g, 0, 1, 0, tx, h, tz)
	-- a few limbs spreading under one broad pad
	for i = 1, 3 do
		local b = a + (i - 2) * 1.6
		limb(g, tx, h, tz, tx + math.cos(b) * 3, h + 1, tz + math.sin(b) * 3)
	end
	clump(g, r, tx, h + 2, tz, r:next(42, 52) / 10, 0.9)
	clump(g, r, tx, h + 3, tz, r:next(22, 30) / 10, 0.9)
	return g.schematic()
end

-- Apple ---------------------------------------------------------------

-- apples among the outermost leaves, mostly on the lower half of the crown
local function apples(g, r, share)
	local shell = {}
	for _, c in pairs(g.cells) do
		if c.kind == "leaf" and (not g.get(c.x, c.y - 1, c.z) or not g.get(c.x + 1, c.y, c.z)
				or not g.get(c.x - 1, c.y, c.z) or not g.get(c.x, c.y, c.z + 1)
				or not g.get(c.x, c.y, c.z - 1)) then
			shell[#shell + 1] = c
		end
	end
	for _, c in ipairs(shell) do
		local low = not g.get(c.x, c.y - 1, c.z)
		if r:next(0, 999) < share * (low and 15 or 6) then
			g.set(c.x, c.y, c.z, "fruit")
		end
	end
end

-- a rounded crown of overlapping clumps on limbs spreading from the top
-- of the trunk at (tx, h, tz)
local function broad_crown(g, r, tx, h, tz, n, reach, rh, rv)
	local a0 = r:next(0, 359) * pi / 180
	for i = 1, n do
		local a = a0 + (i - 1) * 2 * pi / n + r:next(-20, 20) * pi / 180
		local len = r:next(reach * 7, reach * 10) / 10
		local up = r:next(1, 3)
		local ex, ez = tx + math.cos(a) * len, tz + math.sin(a) * len
		limb(g, tx, h, tz, ex, h + up, ez)
		clump(g, r, ex, h + up + 1, ez, r:next(rh * 9, rh * 11) / 10, r:next(rv * 9, rv * 11) / 10)
	end
	clump(g, r, tx, h + 2, tz, rh, rv + 0.3)
end

-- the orchard-style apple: a short trunk, a broad round crown
local function apple_broad(seed)
	local r = PcgRandom(seed)
	local g = grid(APPLE)
	local h = r:next(3, 5)
	local tx, tz = r:next(-1, 1) * 0.6, r:next(-1, 1) * 0.6
	limb(g, 0, -BELOW, 0, tx, h, tz)
	broad_crown(g, r, tx, h, tz, r:next(3, 5), 2.5, 2.6, 1.8)
	apples(g, r, 5)
	return g.schematic()
end

-- a forest apple: a taller, straighter trunk and a higher, narrower crown
local function apple_tall(seed)
	local r = PcgRandom(seed)
	local g = grid(APPLE)
	local h = r:next(6, 9)
	limb(g, 0, -BELOW, 0, 0, h, 0)
	-- a low side branch or two with a small clump
	for _ = 1, r:next(0, 2) do
		local a = r:next(0, 359) * pi / 180
		local y = r:next(3, h - 2)
		local ex, ez = math.cos(a) * 2.5, math.sin(a) * 2.5
		limb(g, 0, y, 0, ex, y + 1, ez)
		clump(g, r, ex, y + 2, ez, 1.8, 1.3)
	end
	broad_crown(g, r, 0, h, 0, r:next(2, 4), 1.8, 2.3, 2.0)
	apples(g, r, 3)
	return g.schematic()
end

local function apple_young(seed)
	local r = PcgRandom(seed)
	local g = grid(APPLE)
	local h = r:next(2, 3)
	limb(g, 0, -BELOW, 0, 0, h, 0)
	clump(g, r, 0, h + 2, 0, r:next(17, 21) / 10, r:next(15, 18) / 10)
	limb(g, 0, h, 0, 0, h + 2, 0)
	apples(g, r, 2)
	return g.schematic()
end

-- an old, gnarled tree standing alone: a 2x2 trunk, low heavy limbs
-- reaching far out, a dead branch
local function apple_old(seed)
	local r = PcgRandom(seed)
	local g = grid(APPLE)
	local h = r:next(4, 5)
	limb(g, 0, -BELOW, 0, 0, h, 0, 2)
	buttresses(g, r, 3, 2, 1)
	broad_crown(g, r, 0.5, h, 0.5, r:next(5, 6), 4.2, 2.8, 1.9)
	local a = r:next(0, 359) * pi / 180
	limb(g, 0.5, h - 1, 0.5, 0.5 + math.cos(a) * 4, h + 3, 0.5 + math.sin(a) * 4)
	apples(g, r, 6)
	return g.schematic()
end

-- Pine ----------------------------------------------------------------

-- snow on every needle that has nothing above it
local function snow(g, r)
	local tops = {}
	for _, c in pairs(g.cells) do
		if c.kind == "leaf" and not g.get(c.x, c.y + 1, c.z) then tops[#tops + 1] = c end
	end
	for _, c in ipairs(tops) do
		if r:next(0, 99) < 85 then g.set(c.x, c.y + 1, c.z, "snow") end
	end
end

-- a cone of tiers: whorls of branches every other node, each holding a
-- disc of needles that droops at its rim
local function spruce(r, g, h, c0, rmax)
	limb(g, 0, -BELOW, 0, 0, h, 0)
	local y = c0
	while y <= h do
		local t = (y - c0) / math.max(1, h - c0)
		local rad = rmax * (1 - t) + 0.6
		local ir = math.ceil(rad)
		for dx = -ir, ir do
			for dz = -ir, ir do
				local d = math.sqrt(dx * dx + dz * dz)
				if d <= rad and (d < rad - 0.8 or r:next(0, 99) < 75) then
					g.set(dx, y, dz, "leaf")
					-- the rim hangs down
					if d > rad - 1.2 and rad > 1.5 then g.set(dx, y - 1, dz, "leaf") end
				end
			end
		end
		-- the whorl of branches
		local s = math.floor(rad) - 1
		if s >= 1 then
			for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
				limb(g, 0, y, 0, d[1] * s, y, d[2] * s)
			end
		end
		-- thin ring between tiers near the top
		if y + 1 <= h and t > 0.6 then
			for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
				g.set(d[1], y + 1, d[2], "leaf")
			end
		end
		y = y + 2
	end
	for i = 1, 2 do g.set(0, h + i, 0, "leaf") end
end

local function pine_spruce(seed, snowy)
	local r = PcgRandom(seed)
	local g = grid(PINE)
	local h = r:next(16, 21)
	spruce(r, g, h, r:next(3, 5), r:next(27, 34) / 10)
	if snowy then snow(g, r) end
	return g.schematic()
end

-- an old-growth spruce: a 2x2 trunk on root flares, bare and stubbed low
-- down where the old branches have fallen away, then a long, slender cone
-- of drooping tiers that is broadest a third of the way up
local function pine_old(seed, snowy)
	local r = PcgRandom(seed)
	local g = grid(PINE)
	local h = r:next(30, 36)
	limb(g, 0, -BELOW, 0, 0, h, 0, 2)
	buttresses(g, r, r:next(4, 6), 2, r:next(1, 2))
	local c0 = math.floor(h * r:next(38, 46) / 100)
	-- stubs of shed branches below the crown
	for _ = 1, r:next(2, 4) do
		local y = r:next(4, c0 - 1)
		local a = r:next(0, 7) * pi / 4
		limb(g, 0.5, y, 0.5, 0.5 + math.cos(a) * 2, y, 0.5 + math.sin(a) * 2)
	end
	local rmax = r:next(50, 60) / 10
	local y = c0
	while y <= h do
		local t = (y - c0) / (h - c0)
		-- widest near the bottom of the crown, narrowing to a spire
		local rad = rmax * (1 - t) ^ 1.1 + 0.6
		local ir = math.ceil(rad) + 1
		for dx = -ir, ir do
			for dz = -ir, ir do
				local d = math.sqrt((dx - 0.5) ^ 2 + (dz - 0.5) ^ 2)
				if d <= rad and (d < rad - 0.8 or r:next(0, 99) < 70) then
					g.set(dx, y, dz, "leaf")
					if d > rad - 1.4 and rad > 2 then
						g.set(dx, y - 1, dz, "leaf")
					end
				end
			end
		end
		-- the whorl: eight boughs
		local sl = rad - 2
		if sl >= 1 then
			for i = 0, 7 do
				local a = i * pi / 4 + r:next(-15, 15) * pi / 180
				limb(g, 0.5, y, 0.5, 0.5 + math.cos(a) * sl, y, 0.5 + math.sin(a) * sl)
			end
		end
		-- needles close round the trunk between the upper tiers
		if t > 0.5 then
			for _, d in ipairs({{-1, 0}, {2, 0}, {0, -1}, {0, 2}, {-1, 1}, {2, 1}, {1, -1}, {1, 2}}) do
				g.set(d[1], y + 1, d[2], "leaf")
			end
		end
		y = y + (t < 0.6 and 3 or 2)
	end
	for i = 1, 3 do g.set(0, h + i, 0, "leaf") end
	if snowy then snow(g, r) end
	return g.schematic()
end

local function pine_small(seed)
	local r = PcgRandom(seed)
	local g = grid(PINE)
	local h = r:next(5, 8)
	limb(g, 0, -BELOW, 0, 0, h, 0)
	for y = 1, h do
		local rad = (r:next(18, 24) / 10) * (1 - (y - 1) / h) + 0.5
		local ir = math.ceil(rad)
		for dx = -ir, ir do
			for dz = -ir, ir do
				local d = math.sqrt(dx * dx + dz * dz)
				if d <= rad and (d < rad - 0.7 or r:next(0, 99) < 70) then
					g.set(dx, y, dz, "leaf")
				end
			end
		end
	end
	g.set(0, h + 1, 0, "leaf")
	return g.schematic()
end

-- krummholz: a spruce at the treeline, stunted and sheared by the wind
-- into a low mat that streams away downwind (+x), with a short flag of a
-- crown leaning the same way
local function pine_krumm(seed, snowy)
	local r = PcgRandom(seed)
	local g = grid(PINE)
	local h = r:next(3, 5)
	local lean = r:next(1, 2)
	limb(g, 0, -BELOW, 0, 0, 1, 0)
	limb(g, 0, 1, 0, lean, h, 0)
	-- the mat: wide and low, cut off on the windward side
	local mr = r:next(28, 36) / 10
	for y = 1, 2 do
		local rad = y == 1 and mr or mr * 0.7
		local cx = y * 0.5
		local ir = math.ceil(rad) + 1
		for dx = -ir, ir do
			for dz = -ir, ir do
				local ex, ez = (dx - cx) / 1.35, dz
				local d = math.sqrt(ex * ex + ez * ez)
				if d <= rad and dx >= -2 + y and (d < rad - 0.8 or r:next(0, 99) < 65) then
					g.set(dx, y, dz, "leaf")
				end
			end
		end
	end
	-- the flag: a few needles round the leaning top
	for y = 3, h + 1 do
		local cx = lean * (y - 1) / h
		local rad = y > h and 0.6 or 1.3
		for dx = -2, 2 do
			for dz = -2, 2 do
				local d = math.sqrt((dx - cx) ^ 2 + dz * dz)
				if d <= rad and dx >= math.floor(cx) - 1 and (d < 0.9 or r:next(0, 99) < 70) then
					g.set(dx, y, dz, "leaf")
				end
			end
		end
	end
	-- wood under the mat, downwind, so no needle is out of reach
	limb(g, 0, 1, 0, math.floor(mr) + 1, 1, 0)
	if snowy then snow(g, r) end
	return g.schematic()
end

local function pine_scots(seed)
	local r = PcgRandom(seed)
	local g = grid(PINE)
	local h = r:next(13, 17)
	local tx, tz = r:next(-15, 15) / 10, r:next(-15, 15) / 10
	local my = math.floor(h * 0.6)
	limb(g, 0, -BELOW, 0, 0, my, 0)
	limb(g, 0, my, 0, tx, h, tz)
	-- an irregular, flat-topped crown on a few branches near the top
	for _ = 1, r:next(3, 5) do
		local a = r:next(0, 359) * pi / 180
		local y = r:next(h - 4, h - 1)
		local len = r:next(20, 35) / 10
		local f = (y - my) / (h - my)
		local bx, bz = tx * f, tz * f
		local ex, ez = bx + math.cos(a) * len, bz + math.sin(a) * len
		limb(g, bx, y, bz, ex, y + 1, ez)
		clump(g, r, ex, y + 2, ez, r:next(18, 26) / 10, 1.2)
	end
	clump(g, r, tx, h + 1, tz, r:next(20, 26) / 10, 1.3)
	-- stubs of shed branches along the bare trunk
	for _ = 1, r:next(1, 3) do
		local y = r:next(3, my)
		local a = r:next(0, 3) * pi / 2
		g.set(math.floor(math.cos(a) + 0.5), y, math.floor(math.sin(a) + 0.5), "wood", 12)
	end
	return g.schematic()
end

-- species -> form -> list of schematic tables
function T.build()
	local function many(n, seed, f, ...)
		local list = {}
		for i = 1, n do list[i] = f(seed + i, ...) end
		return list
	end
	return {
		jungle = {
			emergent = many(4, 7100, emergent),
			canopy = many(6, 7200, canopy),
			understory = many(4, 7300, understory),
			stilt = many(3, 7400, stilt),
		},
		aspen = {
			tall = many(5, 8100, aspen),
			young = many(3, 8200, aspen, true),
		},
		birch = {
			clump = many(4, 8300, function(seed) return birch(seed, 2 + seed % 2) end),
			single = many(4, 8400, birch, 1),
		},
		acacia = {
			umbrella = many(6, 9100, umbrella),
			wide = many(3, 9200, wide),
		},
		apple = {
			broad = many(5, 9700, apple_broad),
			tall = many(4, 9800, apple_tall),
			young = many(3, 9900, apple_young),
			old = many(2, 10000, apple_old),
		},
		pine = {
			spruce = many(5, 9300, pine_spruce),
			snowy = many(4, 9400, pine_spruce, true),
			scots = many(3, 9500, pine_scots),
			small = many(4, 9600, pine_small),
			old = many(4, 9650, pine_old),
			oldsnowy = many(3, 9680, pine_old, true),
			krumm = many(4, 9750, pine_krumm),
			krummsnowy = many(3, 9780, pine_krumm, true),
		},
	}
end

-- Write every tree as a Minetest schematic file (dir: a writable folder,
-- such as the world folder): <species>_<form>_<n>.mts
function T.export(dir)
	local n = 0
	for species, forms in pairs(T.build()) do
		for form, list in pairs(forms) do
			for i, schem in ipairs(list) do
				local mts = core.serialize_schematic(schem, "mts", {})
				local path = ("%s/%s_%s_%d.mts"):format(dir, species, form, i)
				if mts and core.safe_file_write(path, mts) then n = n + 1 end
			end
		end
	end
	return n
end

T.BELOW = BELOW
return T
