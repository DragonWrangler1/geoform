-- Jungle trees for the biome palette, built as schematic tables at load.
--
-- Four forms, a few variants each (fixed seeds, so every world gets the
-- same set):
--   emergent    giants rising above the canopy: a 2x2 trunk on buttress
--               roots, bare to the top, then thick limbs holding flat
--               leaf pads (an umbrella crown)
--   canopy      the main forest layer: a leaning or kinked trunk with
--               branches climbing to rounded leaf clumps
--   understory  short, bushy trees with leaves trailing down
--   stilt       swamp trees standing on arched roots in the shallows
--
-- Leaves hang in short strands under every crown. Wood runs through each
-- leaf clump so no leaf is more than two nodes from it (jungle leaves
-- decay further out).
--
-- Every schematic has two rows below the ground: place it with
-- place_offset_y = -2 and place_center_x, place_center_z.
--
-- The biome palette uses the files these make (schematics/jungle_*.mts);
-- J.export() writes them again after a change here.

local J = {}

local TRUNK, LEAVES = "default:jungletree", "default:jungleleaves"
local BELOW = 2 -- rows under the surface

-- A sparse 3D grid that turns into a schematic table.
local function grid()
	local g = {cells = {}, x0 = 0, x1 = 0, y0 = 0, y1 = 0, z0 = 0, z1 = 0}
	local function key(x, y, z) return (x + 512) * 1048576 + (y + 512) * 1024 + (z + 512) end
	function g.set(x, y, z, kind, p2)
		x, y, z = math.floor(x + 0.5), math.floor(y + 0.5), math.floor(z + 0.5)
		local k = key(x, y, z)
		local c = g.cells[k]
		-- wood wins over leaves
		if c and c.kind == "wood" and kind == "leaf" then return end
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
						data[i] = {name = TRUNK, param2 = c.p2, force_place = true}
					else
						data[i] = {name = LEAVES}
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
	local s = math.floor(rh) - 2
	for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
		if s >= 1 then limb(g, cx, cy, cz, cx + d[1] * s, cy, cz + d[2] * s) end
	end
	g.set(cx, cy, cz, "wood")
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
	local g = grid()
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
	local g = grid()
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
	local g = grid()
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
	local g = grid()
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

-- name -> list of schematic tables
function J.build()
	local out = {emergent = {}, canopy = {}, understory = {}, stilt = {}}
	for i = 1, 4 do out.emergent[i] = emergent(7100 + i) end
	for i = 1, 6 do out.canopy[i] = canopy(7200 + i) end
	for i = 1, 4 do out.understory[i] = understory(7300 + i) end
	for i = 1, 3 do out.stilt[i] = stilt(7400 + i) end
	return out
end

-- Write every tree as a Minetest schematic file (dir: a writable folder,
-- such as the world folder): jungle_<form>_<n>.mts
function J.export(dir)
	local n = 0
	for form, list in pairs(J.build()) do
		for i, schem in ipairs(list) do
			local mts = core.serialize_schematic(schem, "mts", {})
			if mts and core.safe_file_write(("%s/jungle_%s_%d.mts"):format(dir, form, i), mts) then
				n = n + 1
			end
		end
	end
	return n
end

J.BELOW = BELOW
return J
