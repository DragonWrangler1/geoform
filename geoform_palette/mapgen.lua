-- geoform_palette, in the mapgen threads: leaf litter under the aspens.
--
-- Runs after geoform has placed the chunk's trees. Every standing aspen
-- trunk drops litter around its foot in the colour of its own crown
-- (green, gold or amber), browning towards the edge of the ring. Where
-- rings meet, the nearest trunk's colour wins. Like the trees themselves,
-- litter also goes a ring's width into the neighbouring chunks, and the
-- trunks are looked for a ring's width beyond that: whichever chunk lays
-- a column's litter last has seen every tree near it, so a ring across a
-- chunk edge comes out the same whichever side is generated first.

local G = geoform.mapgen
local rnd, floor, sqrt, min, max = G.rnd, math.floor, math.sqrt, math.min, math.max

local function id(name)
	return core.registered_nodes[name] and core.get_content_id(name) or nil
end

local c_air = core.CONTENT_AIR
local c_ignore = core.CONTENT_IGNORE
local c_trunk = id("default:aspen_tree")
local c_litter = id("geoform:leaf_litter")

-- palette entries (geoform_leaf_litter_palette.png, param2 // 4)
local BROWN = {0, 1, 2, 3, 4, 5}
local CROWN = {}       -- leaf node id -> palette entries of its litter
local function crown(name, entries)
	local c = id(name)
	if c then CROWN[c] = entries end
end
crown("default:aspen_leaves", {14, 15, 14, 13})          -- green, a little gold
crown("geoform:aspen_leaves_gold", {11, 12, 13, 11, 12})
crown("geoform:aspen_leaves_amber", {8, 9, 10, 6, 10})   -- orange, amber, some red

-- ground litter can lie on, and plants it may cover
local SOIL, COVER = {}, {[c_air] = true}
for _, n in ipairs({"default:dirt_with_grass", "default:dirt_with_coniferous_litter",
		"default:dirt"}) do
	local c = id(n)
	if c then SOIL[c] = true end
end
for i = 1, 5 do
	local c = id("default:grass_" .. i)
	if c then COVER[c] = true end
end
-- litter laid by a neighbouring chunk that could not yet see all the trees
-- (this chunk's own) is worked out again
COVER[c_litter] = true

local R = 4.5           -- ring radius (nodes from the trunk)
local RI = math.ceil(R)
local CROWN_SEARCH = 24 -- how far up the trunk to look for its leaves

if not (core.ipc_get("geoform_palette:litter") and c_trunk and c_litter and next(CROWN)) then
	return
end

-- Chunks worth looking at, noted by a surface pass (it runs first): some
-- ground in this chunk in the temperate band where aspens grow and no
-- snow lies. Also the height range of that ground, around which the
-- trunks are looked for.
local pending = {}
G.register_surface_pass(function(ctx)
	local top, heat = ctx.top, ctx.heat
	local y0, y1 = ctx.minp.y - 1, ctx.maxp.y
	local lo, hi = math.huge, -math.huge
	for i = 1, ctx.sx * ctx.sz do
		local t = top[i]
		if t >= y0 and t <= y1 and (not heat or (heat[i] >= 30 and heat[i] <= 80)) then
			if t < lo then lo = t end
			if t > hi then hi = t end
		end
	end
	if lo <= hi then
		pending[ctx.minp.x .. "," .. ctx.minp.y .. "," .. ctx.minp.z] = {lo, hi}
	end
end)

local dbuf = {}
local LITTER = "geoform:leaf_litter"
local BAND = 16 -- trunks are looked for this far above and below the ground

core.register_on_generated(function(vm, minp, maxp)
	local key = minp.x .. "," .. minp.y .. "," .. minp.z
	local range = pending[key]
	if not range then return end
	pending[key] = nil
	local emin, emax = vm:get_emerged_area()
	local data = vm:get_data(dbuf)
	local ystride = emax.x - emin.x + 1
	local zstride = ystride * (emax.y - emin.y + 1)
	local function vi(x, y, z)
		return (z - emin.z) * zstride + (y - emin.y) * ystride + (x - emin.x) + 1
	end

	-- 1. Standing trunks in and around the chunk: the foot of an upright
	-- aspen trunk (fallen logs lie on their side), on whatever the tree is
	-- rooted in (the trees reach two nodes into the ground, so that can be
	-- rock), with its crown.
	local trunks = {}
	local ya = max(range[1] - BAND, emin.y + 1)
	local yb = min(range[2] + BAND, emax.y - 2)
	local xa, xb = max(minp.x - 2 * RI, emin.x + 1), min(maxp.x + 2 * RI, emax.x - 1)
	local za, zb = max(minp.z - 2 * RI, emin.z + 1), min(maxp.z + 2 * RI, emax.z - 1)
	for z = za, zb do
		for x = xa, xb do
			local v = vi(x, ya, z)
			for y = ya, yb do
				local below = data[v - ystride]
				if data[v] == c_trunk and below ~= c_air and below ~= c_trunk and not CROWN[below]
						and below ~= c_ignore then
					-- (upright: rotated about the vertical only)
					if vm:get_node_at({x = x, y = y, z = z}).param2 < 4 then
						-- the first leaves beside the trunk going up
						local col = CROWN[data[v + ystride]]
						local w = v + ystride
						for _ = 1, col and 0 or min(CROWN_SEARCH, emax.y - y - 1) do
							col = CROWN[data[w - 1]] or CROWN[data[w + 1]]
								or CROWN[data[w - zstride]] or CROWN[data[w + zstride]]
								or CROWN[data[w + ystride]]
							if col then break end
							w = w + ystride
						end
						if col then trunks[#trunks + 1] = {x, y, z, col} end
					end
					break
				end
				v = v + ystride
			end
		end
	end
	if #trunks == 0 then return end

	-- 2. Nearest trunk for each column within reach of one (in the chunk
	-- and a ring's width around it).
	local wxa, wxb, wza, wzb = minp.x - RI, maxp.x + RI, minp.z - RI, maxp.z + RI
	local near = {}
	for _, t in ipairs(trunks) do
		local tx, tz = t[1], t[3]
		for dz = -RI, RI do
			local z = tz + dz
			if z >= wza and z <= wzb then
				for dx = -RI, RI do
					local x = tx + dx
					if x >= wxa and x <= wxb then
						local d = sqrt(dx * dx + dz * dz)
						if d <= R then
							local k = (z - emin.z) * ystride + (x - emin.x)
							local e = near[k]
							if not e or d < e[1] then near[k] = {d, t, x, z} end
						end
					end
				end
			end
		end
	end

	-- 3. Litter: thick near the trunk, thinning out, the crown's colour
	-- turning to brown towards the edge. Written node by node (a ring is a
	-- few hundred nodes; writing the whole area back would cost far more),
	-- keeping the light already worked out there.
	local pos = {x = 0, y = 0, z = 0}
	local node = {name = LITTER, param1 = 0, param2 = 0}
	for _, e in pairs(near) do
		local d, t, x, z = e[1], e[2], e[3], e[4]
		local f = max(d - 1, 0) / (R - 1)                 -- 0 at the trunk, 1 at the edge
		if rnd(x, z, 801) < 0.95 - 0.6 * f then
			-- the ground within a few nodes of the trunk's foot, from the top
			-- (the same window whichever chunk is looking)
			local yt, yl = min(t[2] + 8, emax.y - 1), max(t[2] - 6, emin.y + 1)
			local v, y = vi(x, yt, z), yt
			while y >= yl and not (COVER[data[v]] and SOIL[data[v - ystride]]) do
				v, y = v - ystride, y - 1
			end
			if y >= yl then
				local list
				if rnd(z, x, 802) < 0.08 + 0.85 * f ^ 1.5 then list = BROWN else list = t[4] end
				local c = list[1 + floor(rnd(x, z, 803) * #list)]
				data[v] = c_litter
				pos.x, pos.y, pos.z = x, y, z
				node.param1 = vm:get_node_at(pos).param1
				node.param2 = c * 4 + floor(rnd(x + 5, z, 804) * 4)
				vm:set_node_at(pos, node)
			end
		end
	end
end)
