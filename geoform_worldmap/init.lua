-- geoform_worldmap
-- World Map item: the whole world drawn from the pregenerated grid
-- (relief shading, seas, lakes, rivers and climate colours), with the
-- holder's position and fog over the parts they have not explored yet.
-- Players with the server privilege see the whole map, without fog.
-- Clicking the map picks a point: it can be kept as a waypoint (shown on
-- the map and as a marker in the world), and players with the teleport
-- privilege can jump there. Sneak-placing the map on a wall hangs it there
-- as a 2x2 picture showing what its owner has explored. The map can also
-- show the tectonic plates (their boundaries and how they move), and it
-- names the world's planet and where it is in the plate cycle.
--
-- The base image is rendered once per world and cached in the world's
-- grid folder; it is sent to clients as media. Exploration is kept per
-- player in a 128x128 bit mask (player meta), and the fog is sent as a
-- small inline [png: texture each time the map is opened.

local floor, min, max = math.floor, math.min, math.max
local sbyte, schar = string.byte, string.char

local MAP_PX = 1024   -- base image size
local FOG_N = 128     -- exploration grid
local REVEAL = 1      -- explored radius around the player, in fog cells
local TEX = "geoform_worldmap.png"
local PLATE_TEX = "geoform_worldmap_plates.png"
local PLATE_CACHE = "worldmap_plates_v1.png"
-- the landscape's history (timelapse.bin from pregeneration), all frames
-- in one image, top to bottom
local HIST_TEX = "geoform_worldmap_history.png"
local HIST_CACHE = "worldmap_history_v1.png"
local hist -- {frames, w, h} once the strip is ready
-- cached image in the world's grid folder (renamed whenever the drawing
-- changes, so existing worlds draw it again)
local CACHE = "worldmap_v2.png"

local datapath -- set once the grid is loaded
local ready = false
local X, Z, blocksize, offx, offz
local MAP_H -- base image height (MAP_PX wide)

----------------------------------------------------------------------------
-- Rendering
----------------------------------------------------------------------------

local function reader(str, bytes, signed)
	local half, full = 256 ^ bytes / 2, 256 ^ bytes
	return function(i)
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
		if signed and n >= half then n = n - full end
		return n
	end
end

local function mix(a, b, t)
	return a + (b - a) * t
end

-- Land colour from biome heat (about 0..100) and humidity (0..100).
local function land_colour(heat, hum, height)
	local r, g, b
	if heat < 12 then
		r, g, b = 236, 240, 244 -- snow and ice
	elseif hum < 28 then
		r, g, b = 214, 190, 136 -- desert
		if heat > 60 then r, g, b = 210, 170, 112 end
	else
		-- from dry grassland to forest, cooler greens towards the poles
		local wet = min(max((hum - 28) / 50, 0), 1)
		r, g, b = mix(176, 70, wet), mix(178, 128, wet), mix(104, 66, wet)
		if heat < 30 then
			local t = (30 - heat) / 18
			r, g, b = mix(r, 120, t), mix(g, 140, t), mix(b, 120, t)
		end
	end
	-- high ground fades to rock and then snow
	if height > 260 then
		local t = min((height - 260) / 200, 1)
		r, g, b = mix(r, 150, t), mix(g, 142, t), mix(b, 132, t)
	end
	if height > 420 then
		local t = min((height - 420) / 120, 1)
		r, g, b = mix(r, 240, t), mix(g, 242, t), mix(b, 246, t)
	end
	return r, g, b
end

local function render(maps, meta)
	local S = geoform.settings
	local sea = S.sea_level
	local dem = reader(maps.dem, 2, true)
	local lakes = reader(maps.lakes, 2, true)
	local rivers = reader(maps.rivers, 4, false)
	local geo = reader(maps.geo, 1, false)
	local heat = maps.heat and reader(maps.heat, 1, false)
	local hum = maps.humidity and reader(maps.humidity, 1, false)
	local rmin = 0.4e6 / (blocksize * blocksize) -- rivers drawn from here
	local W = MAP_PX
	local H = floor(W * Z / X + 0.5)
	local parts, chunk = {}, {}
	local band = bit.band
	for py = 0, H - 1 do
		-- north up: the top row is the largest z
		local cz = min(floor((H - 1 - py + 0.5) * Z / H), Z - 1)
		for px = 0, W - 1 do
			local cx = min(floor((px + 0.5) * X / W), X - 1)
			local i = cz * X + cx + 1
			local h, l = dem(i), lakes(i)
			local r, g, b
			if l > h + 0.5 then
				r, g, b = 70, 130, 200 -- lake
			elseif h < sea and band(geo(i), 128) == 0 then
				local t = min((sea - h) / 120, 1)
				r, g, b = mix(96, 22, t), mix(160, 64, t), mix(206, 128, t) -- sea
			elseif rivers(i) >= rmin then
				r, g, b = 56, 112, 196 -- river
			else
				local ht = heat and heat(i) - 50 - max(h - sea - 20, 0) * 0.24 or 50
				r, g, b = land_colour(ht, hum and hum(i) or 50, h - sea)
				-- hillshade, light from the north-west: slopes rising to the
				-- south-east face the light and are brighter
				local xw, xe = cx > 0 and i - 1 or i, cx < X - 1 and i + 1 or i
				local zn, zs = cz < Z - 1 and i + X or i, cz > 0 and i - X or i
				local s = ((dem(xe) - dem(xw)) + (dem(zs) - dem(zn))) * 0.012
				s = 1 + max(min(s, 0.45), -0.45)
				r, g, b = r * s, g * s, b * s
			end
			chunk[#chunk + 1] = schar(min(floor(r), 255), min(floor(g), 255), min(floor(b), 255), 255)
		end
		parts[#parts + 1] = table.concat(chunk)
		chunk = {}
	end
	return core.encode_png(W, H, table.concat(parts), 6)
end

-- The plates overlay (transparent, the size of the base image): plate
-- boundaries coloured by how the plates on either side move relative to
-- each other (red: converging, yellow: pulling apart, white: sliding
-- past), and an arrow from the middle of each plate in the direction it
-- moves. Nil if the grid has no plate map.
-- The time-lapse strip: every frame of timelapse.bin drawn like the map
-- (sea, lakes, land coloured by the final climate, hillshade), stacked top
-- to bottom. Returns the PNG, and the frame count and size; nil without
-- the file.
local function render_history(maps)
	local f = io.open(datapath .. "timelapse.bin", "rb")
	if not f then return nil end
	local raw = f:read("*a")
	f:close()
	local ok, data = pcall(core.decompress, raw, "zstd")
	if not ok or not data then return nil end
	local nl = data:find("\n", 1, true)
	local info = nl and core.parse_json(data:sub(1, nl - 1))
	if not info then return nil end
	local W, H, NF, sea = info.w, info.h, info.frames, info.sea or 1
	local heat = maps.heat and reader(maps.heat, 1, false)
	local hum = maps.humidity and reader(maps.humidity, 1, false)
	local parts, chunk = {}, {}
	local base = nl
	for fr = 0, NF - 1 do
		local fb = base + fr * W * H * 3
		local function hgt(qx, py)
			qx = min(max(qx, 0), W - 1)
			py = min(max(py, 0), H - 1)
			local o = fb + (py * W + qx) * 3 + 1
			local a, b = sbyte(data, o, o + 1)
			local v = a * 256 + b
			return v >= 32768 and v - 65536 or v
		end
		for py = H - 1, 0, -1 do -- north up: the last row is the largest z
			local cz = min(floor((py + 0.5) * Z / H), Z - 1)
			for qx = 0, W - 1 do
				local cx = min(floor((qx + 0.5) * X / W), X - 1)
				local i = cz * X + cx + 1
				local h = hgt(qx, py)
				local lake = sbyte(data, fb + (py * W + qx) * 3 + 3) == 1
				local r, g, b
				if lake then
					r, g, b = 70, 130, 200
				elseif h < sea then
					local t = min((sea - h) / 120, 1)
					r, g, b = mix(96, 22, t), mix(160, 64, t), mix(206, 128, t)
				else
					local ht = heat and heat(i) - 50 - max(h - sea - 20, 0) * 0.24 or 50
					r, g, b = land_colour(ht, hum and hum(i) or 50, h - sea)
					local s = ((hgt(qx + 1, py) - hgt(qx - 1, py)) + (hgt(qx, py - 1) - hgt(qx, py + 1))) * 0.006
					s = 1 + max(min(s, 0.45), -0.45)
					r, g, b = r * s, g * s, b * s
				end
				chunk[#chunk + 1] = schar(min(floor(r), 255), min(floor(g), 255), min(floor(b), 255), 255)
			end
			parts[#parts + 1] = table.concat(chunk)
			chunk = {}
		end
	end
	return core.encode_png(W, H * NF, table.concat(parts), 6), NF, W, H
end

local function render_plates(maps, meta)
	if not maps.plate or type(meta.plates) ~= "table" then return nil end
	local plate = reader(maps.plate, 1, false)
	local plates = meta.plates
	local W = MAP_PX
	local H = floor(W * Z / X + 0.5)
	-- plate per pixel, and each plate's middle (mean pixel)
	local P, sx, sy, n = {}, {}, {}, {}
	for py = 0, H - 1 do
		local cz = min(floor((H - 1 - py + 0.5) * Z / H), Z - 1)
		for px = 0, W - 1 do
			local cx = min(floor((px + 0.5) * X / W), X - 1)
			local k = plate(cz * X + cx + 1)
			P[py * W + px + 1] = k
			sx[k], sy[k], n[k] = (sx[k] or 0) + px, (sy[k] or 0) + py, (n[k] or 0) + 1
		end
	end
	local mid = {}
	for k, c in pairs(n) do mid[k] = {sx[k] / c, sy[k] / c} end
	-- motion of plate k on the map, in pixels per unit (north up)
	local function vel(k)
		local pl = plates[k]
		if type(pl) ~= "table" then return 0, 0 end
		return (tonumber(pl.vx) or 0) * W / X, -(tonumber(pl.vy) or 0) * H / Z
	end
	-- boundary colour between plates a and b: from their motion along the
	-- line between their middles
	local kinds = {}
	local function kind(a, b)
		local key = a * 256 + b
		local c = kinds[key]
		if c then return c end
		local ma, mb = mid[a], mid[b]
		local dx, dy = mb[1] - ma[1], mb[2] - ma[2]
		local d = math.sqrt(dx * dx + dy * dy)
		local vax, vay = vel(a)
		local vbx, vby = vel(b)
		local rx, ry = vax - vbx, vay - vby
		local rl = math.sqrt(rx * rx + ry * ry)
		local closing = d > 0 and (rx * dx + ry * dy) / d or 0
		if rl < 1e-9 or math.abs(closing) < 0.4 * rl then
			c = "\240\240\240\230" -- sliding past
		elseif closing > 0 then
			c = "\230\40\30\240" -- converging
		else
			c = "\250\210\40\240" -- pulling apart
		end
		kinds[key] = c
		return c
	end
	local px = {}
	local clear = "\0\0\0\0"
	for i = 1, W * H do px[i] = clear end
	for py = 0, H - 1 do
		for x = 0, W - 1 do
			local i = py * W + x + 1
			local k = P[i]
			local o = x < W - 1 and P[i + 1] ~= k and P[i + 1]
				or py < H - 1 and P[i + W] ~= k and P[i + W] or nil
			if o then
				local c = kind(k, o)
				px[i] = c
				if x < W - 1 then px[i + 1] = c end
			end
		end
	end
	-- arrows: a dark-edged line from each plate's middle, with a head
	local vmax = 0
	for k in pairs(mid) do
		local vx, vy = vel(k)
		vmax = max(vmax, math.sqrt(vx * vx + vy * vy))
	end
	local function dot(x, y, c)
		x, y = floor(x + 0.5), floor(y + 0.5)
		if x >= 0 and y >= 0 and x < W and y < H then px[y * W + x + 1] = c end
	end
	local function line(x0, y0, x1, y1, c, wd)
		local steps = max(math.abs(x1 - x0), math.abs(y1 - y0), 1)
		for s = 0, steps do
			local x, y = x0 + (x1 - x0) * s / steps, y0 + (y1 - y0) * s / steps
			for oy = -wd, wd do for ox = -wd, wd do dot(x + ox, y + oy, c) end end
		end
	end
	if vmax > 0 then
		local L = 0.06 * W
		for k, m in pairs(mid) do
			local vx, vy = vel(k)
			local v = math.sqrt(vx * vx + vy * vy)
			if n[k] > 400 and v > 0.05 * vmax then
				local ux, uy = vx / v, vy / v
				local len = L * (0.35 + 0.65 * v / vmax)
				local x1, y1 = m[1] + ux * len, m[2] + uy * len
				local hx, hy = x1 - ux * 9, y1 - uy * 9
				for pass = 1, 2 do
					local c, wd = pass == 1 and "\20\20\20\220" or "\255\255\255\250", pass == 1 and 2 or 1
					line(m[1], m[2], x1, y1, c, wd)
					line(x1, y1, hx - uy * 6, hy + ux * 6, c, wd)
					line(x1, y1, hx + uy * 6, hy - ux * 6, c, wd)
				end
			end
		end
	end
	return core.encode_png(W, H, table.concat(px), 9)
end

----------------------------------------------------------------------------
-- Exploration
----------------------------------------------------------------------------

local masks = {} -- player name -> table of FOG_N*FOG_N booleans (1-based)

local function fog_cell(pos)
	local fx = floor((pos.x + offx) / (X * blocksize) * FOG_N)
	local fz = floor((pos.z + offz) / (Z * blocksize) * FOG_N)
	return min(max(fx, 0), FOG_N - 1), min(max(fz, 0), FOG_N - 1)
end

local function load_mask(player)
	local m = {}
	local s = player:get_meta():get_string("geoform:explored")
	s = s ~= "" and core.decompress(core.decode_base64(s) or "", "deflate") or ""
	for k = 1, FOG_N * FOG_N do
		local byte = sbyte(s, floor((k - 1) / 8) + 1) or 0
		m[k] = floor(byte / 2 ^ ((k - 1) % 8)) % 2 == 1
	end
	return m
end

local function save_mask(player, m)
	local out = {}
	for o = 0, FOG_N * FOG_N / 8 - 1 do
		local v = 0
		for bitn = 0, 7 do
			if m[o * 8 + bitn + 1] then v = v + 2 ^ bitn end
		end
		out[o + 1] = schar(v)
	end
	player:get_meta():set_string("geoform:explored",
		core.encode_base64(core.compress(table.concat(out), "deflate")))
end

local function explore(player)
	local name = player:get_player_name()
	local m = masks[name]
	if not m then m = load_mask(player); masks[name] = m end
	local fx, fz = fog_cell(player:get_pos())
	local changed = false
	for dz = -REVEAL, REVEAL do
		for dx = -REVEAL, REVEAL do
			local x, z = fx + dx, fz + dz
			if x >= 0 and z >= 0 and x < FOG_N and z < FOG_N then
				local k = z * FOG_N + x + 1
				if not m[k] then m[k] = true; changed = true end
			end
		end
	end
	if changed then save_mask(player, m) end
end

-- The fog as an inline texture: parchment over unexplored cells. With a
-- view (u0, v0, wu, hv: map window, 0..1, north up), only that part.
local function fog_texture(name, u0, v0, wu, hv)
	u0, v0, wu, hv = u0 or 0, v0 or 0, wu or 1, hv or 1
	local m = masks[name] or {}
	local px = {}
	for row = 0, FOG_N - 1 do
		local fv = min(floor((v0 + (row + 0.5) / FOG_N * hv) * FOG_N), FOG_N - 1)
		local z = FOG_N - 1 - fv -- north up
		for col = 0, FOG_N - 1 do
			local x = min(floor((u0 + (col + 0.5) / FOG_N * wu) * FOG_N), FOG_N - 1)
			px[#px + 1] = m[z * FOG_N + x + 1] and "\0\0\0\0" or "\218\200\160\242"
		end
	end
	local png = core.encode_png(FOG_N, FOG_N, table.concat(px), 9)
	return "[png:" .. core.encode_base64(png)
end

----------------------------------------------------------------------------
-- Item and formspec
----------------------------------------------------------------------------

-- player name -> {k, cu, cv, u0, v0, wu, hv}: zoom level (index into
-- ZOOMS), view centre and the window last shown (map units, north up)
local views = {}
local plates_ready = false
local picks = {}  -- player name -> {x, z}: the point picked on the map
local chosen = {} -- player name -> index of the waypoint selected in the list
local huds = {}   -- player name -> HUD ids of their waypoint markers

local PICK_N = 32      -- clickable cells per side of the map
-- Zoom levels. Formspecs cannot report where an image was clicked, so the
-- map is covered by PICK_N x PICK_N buttons; zooming in (a [combine crop of
-- the map image) makes them fine enough: at 64x a cell is about one grid
-- cell of the world.
local ZOOMS = {1, 4, 16, 64}
local MAX_WAYPOINTS = 30
local WP_COLOUR = 0xffd040

-- Ground (or water) height at a world position, from the grid.
local GH, GW = {}, {}
local function ground(x, z)
	geoform.grid().generate_columns(floor(x), floor(z), 1, 1, GH, GW, nil, false)
	local h, w = GH[1], GW[1]
	return (w and w > h) and floor(w) or h
end

-- World position <-> map position (0..1, north up).
local function to_map(x, z)
	return (x + offx) / (X * blocksize), 1 - (z + offz) / (Z * blocksize)
end
local function to_world(u, v)
	return floor(u * X * blocksize - offx), floor((1 - v) * Z * blocksize - offz)
end

----------------------------------------------------------------------------
-- Waypoints (player meta, JSON list of {name, x, y, z})
----------------------------------------------------------------------------

local function get_waypoints(player)
	local s = player:get_meta():get_string("geoform:waypoints")
	local list = s ~= "" and core.parse_json(s) or nil
	return type(list) == "table" and list or {}
end

local function show_huds(player)
	local name = player:get_player_name()
	for _, id in ipairs(huds[name] or {}) do player:hud_remove(id) end
	local ids = {}
	for _, wp in ipairs(get_waypoints(player)) do
		ids[#ids + 1] = player:hud_add({
			type = "waypoint",
			name = wp.name,
			text = "m",
			number = WP_COLOUR,
			world_pos = {x = wp.x, y = wp.y + 1, z = wp.z},
		})
	end
	huds[name] = ids
end

local function set_waypoints(player, list)
	player:get_meta():set_string("geoform:waypoints", core.write_json(list))
	show_huds(player)
end

----------------------------------------------------------------------------
-- Teleport
----------------------------------------------------------------------------

-- Moves the player to the ground at x, z. The height comes from the grid
-- first (the area may not exist yet); once the area is generated the
-- player is set on the topmost solid node of the column.
local function teleport(player, x, z)
	local name = player:get_player_name()
	local y = ground(x, z) + 2
	player:set_pos({x = x, y = y, z = z})
	local p1, p2 = {x = x, y = y - 40, z = z}, {x = x, y = y + 40, z = z}
	core.emerge_area(p1, p2, function(_, _, remaining)
		if remaining > 0 then return end
		local pl = core.get_player_by_name(name)
		if not pl then return end
		local pos = pl:get_pos()
		if math.abs(pos.x - x) > 2 or math.abs(pos.z - z) > 2 then return end
		for yy = p2.y, p1.y, -1 do
			local node = core.get_node({x = x, y = yy, z = z})
			local def = core.registered_nodes[node.name]
			if node.name ~= "ignore" and def and (def.walkable or def.liquidtype ~= "none") then
				if math.abs(pos.y - (yy + 1)) > 1 then
					pl:set_pos({x = x, y = yy + 1, z = z})
				end
				return
			end
		end
	end)
	core.chat_send_player(name, ("Teleported to %d, %d."):format(x, z))
end

----------------------------------------------------------------------------
-- Planet seeds (server admins): every seed of this world's planet, by
-- stage of the plate cycle, in a text box that can be copied from
----------------------------------------------------------------------------

-- Decimal string of q * m + a, for a whole number q given as a decimal
-- string and small whole numbers m and a (seeds can exceed 2^53).
local function big_muladd(q, m, a)
	local out, carry = {}, a
	for i = #q, 1, -1 do
		local v = tonumber(q:sub(i, i)) * m + carry
		out[#out + 1] = v % 10
		carry = floor(v / 10)
	end
	while carry > 0 do
		out[#out + 1] = carry % 10
		carry = floor(carry / 10)
	end
	local s = {}
	for i = #out, 1, -1 do s[#s + 1] = out[i] end
	return (table.concat(s):gsub("^0+(%d)", "%1"))
end

local function planet_seeds_text()
	local S = geoform.settings
	if (S.seed_scheme or 0) == 0 then
		return "This world's plate time is set by the plate_age setting, so the seed does not choose it."
	end
	local wn = S.window_seeds or 12000
	local qs = ("%d"):format(S.planet or 0)
	local here, limit
	if S.seed_scheme == 1 then
		-- (old worlds: seeds wrap every 2000000)
		here = floor((S.age or 0) * 1000 + 0.5) - (S.planet or 0) * wn
		limit = math.min(wn, 2000000 - (S.planet or 0) * wn)
	else
		here = floor((S.planet_time or 0) * 1000 + 0.5)
		limit = wn
	end
	local function seed(o) return big_muladd(qs, wn, o) end
	local lines = {
		("Planet %s: seeds %s to %s"):format(qs, seed(0), seed(limit - 1)),
		"Within the planet, 1000 seeds are one unit of plate time.",
	}
	if S.seed_scheme == 1 then
		lines[#lines + 1] = "(An older world: adding any multiple of 2000000 to a seed gives the same world.)"
	end
	lines[#lines + 1] = ""
	local cycle, stages
	if geoform.plate_cycle then cycle, stages = geoform.plate_cycle() end
	if not cycle then
		lines[#lines + 1] = "This world has no plate cycle, so its history has no named stages."
		return table.concat(lines, "\n")
	end
	local c = 0
	while c * cycle < limit do
		for i, st in ipairs(stages) do
			local a = c * cycle + math.ceil(st[1] * cycle)
			local b = c * cycle + (stages[i + 1] and math.ceil(stages[i + 1][1] * cycle) or cycle) - 1
			if b >= limit then b = limit - 1 end
			if a <= b then
				local mark = (here >= a and here <= b) and "   <- this world" or ""
				lines[#lines + 1] = ("%s - %s   %s%s"):format(seed(a), seed(b), st[2], mark)
			end
		end
		c = c + 1
	end
	return table.concat(lines, "\n")
end

local function show_planet_seeds(name)
	local esc = core.formspec_escape
	core.show_formspec(name, "geoform:planet_seeds", table.concat({
		"formspec_version[4]",
		"size[15,12]",
		"label[0.3,0.5;Seeds of this planet, by stage of the plate cycle (select and copy)]",
		("textarea[0.3,0.9;14.4,9.9;seeds;;%s]"):format(esc(planet_seeds_text())),
		"button[0.3,11;3,0.8;back;Back to the map]",
		"button_exit[11.7,11;3,0.8;close;Close]",
	}))
end

----------------------------------------------------------------------------
-- Formspec
----------------------------------------------------------------------------

local function show_map(player)
	local name = player:get_player_name()
	if not ready then
		core.chat_send_player(name, "The world map is still being drawn.")
		return
	end
	explore(player)
	local pos = player:get_pos()
	local u, v = to_map(pos.x, pos.z)
	u, v = min(max(u, 0), 1), min(max(v, 0), 1)
	-- (server admins see it all; their exploration is still recorded)
	local full = core.check_player_privs(name, {server = true})
	local can_tp = core.check_player_privs(name, {teleport = true})
	-- the window shown: whole pixels of the base image around the centre
	local view = views[name]
	if not view then view = {k = 1, cu = 0.5, cv = 0.5}; views[name] = view end
	local zoom = ZOOMS[view.k]
	local pw, ph = floor(MAP_PX / zoom), floor(MAP_H / zoom)
	local px0 = min(max(floor(view.cu * MAP_PX - pw / 2 + 0.5), 0), MAP_PX - pw)
	local py0 = min(max(floor(view.cv * MAP_H - ph / 2 + 0.5), 0), MAP_H - ph)
	local u0, v0, wu, hv = px0 / MAP_PX, py0 / MAP_H, pw / MAP_PX, ph / MAP_H
	view.u0, view.v0, view.wu, view.hv = u0, v0, wu, hv
	local base = zoom == 1 and TEX
		or ("[combine:%dx%d:%d,%d=%s"):format(pw, ph, -px0, -py0, TEX)
	local history = view.history and hist
	local fog = not full and fog_texture(name, u0, v0, wu, hv) or nil
	-- the map's place in the window: as large as fits in the square
	-- (size), keeping the shape of the world, centred
	local S0, size = 0.3, 11.4
	local mw, mh = size, size
	if MAP_H > MAP_PX then mw = size * MAP_PX / MAP_H else mh = size * MAP_H / MAP_PX end
	local mx0, my0 = S0 + (size - mw) / 2, S0 + (size - mh) / 2
	local rect = ("%f,%f;%f,%f"):format(mx0, my0, mw, mh)
	-- map position of a world point, or nil outside the view
	local function place(x, z)
		local mu, mv = to_map(x, z)
		mu, mv = (mu - u0) / wu, (mv - v0) / hv
		if mu < 0 or mv < 0 or mu > 1 or mv > 1 then return nil end
		return mx0 + mu * mw, my0 + mv * mh
	end
	local esc = core.formspec_escape
	local fs = {
		"formspec_version[4]",
		"size[17.4,13]",
		"bgcolor[#00000088;true]",
		"box[0.2,0.2;11.6,11.6;#4a3b28]",
	}
	if history then
		-- the whole map, at a step of its history or playing through it
		if view.play then
			fs[#fs + 1] = ("animated_image[%s;hanim;%s;%d;%d;1]"):format(rect,
				HIST_TEX, hist.frames, 700)
		else
			fs[#fs + 1] = ("image[%s;%s]"):format(rect,
				esc(("%s^[verticalframe:%d:%d"):format(HIST_TEX, hist.frames, view.hframe or 0)))
		end
	else
		fs[#fs + 1] = ("image[%s;%s]"):format(rect, esc(base))
	end
	if view.plates and plates_ready and not history then
		local ptex = zoom == 1 and PLATE_TEX
			or ("[combine:%dx%d:%d,%d=%s"):format(pw, ph, -px0, -py0, PLATE_TEX)
		fs[#fs + 1] = ("image[%s;%s]"):format(rect, esc(ptex))
	end
	if fog then fs[#fs + 1] = ("image[%s;%s]"):format(rect, esc(fog)) end
	local function add(s) fs[#fs + 1] = s end
	-- waypoints
	local list = get_waypoints(player)
	local items = {}
	for k, wp in ipairs(list) do
		local mx, my = place(wp.x, wp.z)
		if mx then
			add(("box[%f,%f;0.2,0.2;#000000]"):format(mx - 0.1, my - 0.1))
			add(("box[%f,%f;0.12,0.12;#ffd040]"):format(mx - 0.06, my - 0.06))
			add(("label[%f,%f;%s]"):format(mx + 0.15, my, esc(wp.name)))
		end
		items[k] = esc(("%s (%d, %d)"):format(wp.name, wp.x, wp.z))
	end
	-- the picked point
	local pick = picks[name]
	if pick then
		local mx, my = place(pick.x, pick.z)
		if mx then
			add(("box[%f,%f;0.36,0.06;#ffffff]"):format(mx - 0.18, my - 0.03))
			add(("box[%f,%f;0.06,0.36;#ffffff]"):format(mx - 0.03, my - 0.18))
		end
	end
	-- the player
	local mx, my = place(pos.x, pos.z)
	if mx then
		add(("box[%f,%f;0.24,0.24;#000000]"):format(mx - 0.12, my - 0.12))
		add(("box[%f,%f;0.16,0.16;#ff3030]"):format(mx - 0.08, my - 0.08))
	end
	-- clickable cells over the map
	local cw, ch = mw / PICK_N, mh / PICK_N
	for j = 0, PICK_N - 1 do
		for i = 0, PICK_N - 1 do
			add(("image_button[%.3f,%.3f;%.3f,%.3f;blank.png;p%d_%d;;false;false]"):format(
				mx0 + i * cw, my0 + j * ch, cw, ch, i, j))
		end
	end
	-- side panel
	local px, pz = pick and pick.x or floor(pos.x), pick and pick.z or floor(pos.z)
	add("label[12.1,0.5;Click the map to pick a point.]")
	add(("field[12.1,1.2;2.3,0.8;px;X;%d]"):format(px))
	add(("field[14.6,1.2;2.3,0.8;pz;Z;%d]"):format(pz))
	add("field_close_on_enter[px;false]")
	add("field_close_on_enter[pz;false]")
	add("field[12.1,2.6;4.8,0.8;wpname;Waypoint name;]")
	add("field_close_on_enter[wpname;false]")
	add("button[12.1,3.6;4.8,0.8;addwp;Add waypoint]")
	if full then
		-- (server admins) every seed of this planet
		if can_tp then add("button[12.1,4.5;2.35,0.8;tp;Teleport there]") end
		add(("button[%s,4.5;%s,0.8;seeds;Planet seeds]"):format(can_tp and "14.55" or "12.1",
			can_tp and "2.35" or "4.8"))
	elseif can_tp then
		add("button[12.1,4.5;4.8,0.8;tp;Teleport there]")
	end
	add("label[12.1,5.8;Waypoints]")
	add(("textlist[12.1,6.1;4.8,3.7;wplist;%s;%d]"):format(table.concat(items, ","), chosen[name] or 0))
	add("button[12.1,10.0;4.8,0.8;delwp;Remove waypoint]")
	add(("label[0.3,12.2;%s]"):format(esc(("Position %d, %d (height %d)"):format(pos.x, pos.z, pos.y))))
	add(("label[0.3,12.7;%s]"):format(esc(("Zoom %dx: each click square is about %d nodes across"):format(
		zoom, floor(wu * X * blocksize / PICK_N + 0.5)))))
	add("button[4.6,11.95;0.8,0.8;zoomout;-]")
	add("button[5.5,11.95;0.8,0.8;zoomin;+]")
	add("button[6.4,11.95;2.4,0.8;me;Centre on me]")
	if plates_ready then
		add(("button[8.9,11.95;1.7,0.8;plates;%s]"):format(view.plates and "Hide plates" or "Plates"))
		add(("tooltip[plates;%s]"):format(esc("Tectonic plates: boundaries where they converge (red), "
			.. "pull apart (yellow) or slide past each other (white); arrows show how each plate moves")))
	end
	add("button_exit[10.7,11.95;1.1,0.8;close;Close]")
	if hist then
		add(("button[12.1,10.95;2.35,0.8;history;%s]"):format(view.history and "Back to map" or "History"))
		add(("tooltip[history;%s]"):format(esc("How this landscape formed: mountains rising and rivers "
			.. "carving it, from the starting landscape to the world as it is now")))
		if view.history then
			add(("button[14.55,10.95;2.35,0.8;play;%s]"):format(view.play and "Pause" or "Play"))
			-- (over the map: the step shown, and a slider to choose it)
			local k = view.hframe or 0
			add("box[0.3,10.95;11.4,0.75;#00000099]")
			add(("scrollbaroptions[min=0;max=%d;smallstep=1;largestep=1;thumbsize=1]"):format(hist.frames - 1))
			add(("scrollbar[0.5,11.3;11.0,0.3;horizontal;hframe;%d]"):format(k))
			local what = k == 0 and "the starting landscape"
				or k == hist.frames - 1 and "the world as it is now"
				or ("erosion step %d of %d"):format(k, hist.frames - 2)
			add(("label[0.5,11.1;%s]"):format(esc(view.play and "Playing the history"
				or ("History: " .. what))))
		end
	end
	-- the planet, and where it is in the plate cycle
	local S = geoform.settings
	add(("label[12.1,12.2;%s]"):format(esc(("Planet %d, plate time %.3f"):format(S.planet or 0, S.planet_time or S.age or 0))))
	local phase, frac
	if geoform.plate_phase then phase, frac = geoform.plate_phase() end
	if phase then
		add(("label[12.1,12.7;%s]"):format(esc(("%s (%d%% of the cycle)"):format(phase, floor(frac * 100)))))
	end
	core.show_formspec(name, "geoform:world_map", table.concat(fs))
end

local function clamp_world(x, z)
	local x0, z0 = to_world(0, 1)
	local x1, z1 = to_world(1, 0)
	return min(max(x, x0), x1 - 1), min(max(z, z0), z1 - 1)
end

core.register_on_player_receive_fields(function(player, formname, fields)
	if formname == "geoform:planet_seeds" then
		if fields.back then show_map(player) end
		return true
	end
	if formname ~= "geoform:world_map" then return end
	if fields.seeds then
		if core.check_player_privs(player, {server = true}) then
			show_planet_seeds(player:get_player_name())
		end
		return true
	end
	if fields.quit then return true end
	local name = player:get_player_name()
	-- typed coordinates
	local fx, fz = tonumber(fields.px), tonumber(fields.pz)
	if fx and fz then
		local x, z = clamp_world(floor(fx), floor(fz))
		picks[name] = {x = x, z = z}
	end
	-- a click on the map
	for key in pairs(fields) do
		local i, j = key:match("^p(%d+)_(%d+)$")
		if i then
			local view = views[name] or {u0 = 0, v0 = 0, wu = 1, hv = 1}
			local u = view.u0 + (tonumber(i) + 0.5) / PICK_N * view.wu
			local v = view.v0 + (tonumber(j) + 0.5) / PICK_N * view.hv
			local x, z = to_world(u, v)
			picks[name] = {x = x, z = z}
			break
		end
	end
	local list = get_waypoints(player)
	if fields.wplist then
		local ev = core.explode_textlist_event(fields.wplist)
		local wp = list[ev.index]
		if wp then
			chosen[name] = ev.index
			picks[name] = {x = wp.x, z = wp.z}
		end
	end
	local pick = picks[name]
	local view = views[name]
	if (fields.zoomin or fields.zoomout or fields.me) and view then
		if fields.zoomin then
			-- in around the picked point (or the middle of the view)
			if pick then view.cu, view.cv = to_map(pick.x, pick.z) end
			view.k = min(view.k + 1, #ZOOMS)
		elseif fields.zoomout then
			view.k = max(view.k - 1, 1)
		else
			local pos = player:get_pos()
			view.cu, view.cv = to_map(pos.x, pos.z)
			if view.k == 1 then view.k = 2 end
		end
		-- keep the centre where the window actually is after clamping
		local zoom = ZOOMS[view.k]
		local hw, hh = 0.5 / zoom, 0.5 / zoom
		view.cu = min(max(view.cu, hw), 1 - hw)
		view.cv = min(max(view.cv, hh), 1 - hh)
	elseif fields.plates and view then
		view.plates = not view.plates
	elseif fields.history and view and hist then
		view.history = not view.history
		view.play = false
	elseif fields.play and view and view.history then
		view.play = not view.play
	elseif fields.hframe and view and view.history then
		local ev = core.explode_scrollbar_event(fields.hframe)
		if ev.type ~= "CHG" then return true end
		view.hframe = min(max(ev.value, 0), hist.frames - 1)
		view.play = false
	elseif fields.addwp and pick then
		if #list >= MAX_WAYPOINTS then
			core.chat_send_player(name, ("You can keep up to %d waypoints."):format(MAX_WAYPOINTS))
		else
			local label = (fields.wpname or ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 40)
			if label == "" then label = "Waypoint " .. (#list + 1) end
			list[#list + 1] = {name = label, x = pick.x, y = ground(pick.x, pick.z), z = pick.z}
			set_waypoints(player, list)
			chosen[name] = #list
		end
	elseif fields.delwp then
		local k = chosen[name]
		if k and list[k] then
			table.remove(list, k)
			set_waypoints(player, list)
			chosen[name] = nil
		end
	elseif fields.tp and pick then
		if core.check_player_privs(name, {teleport = true}) then
			teleport(player, pick.x, pick.z)
			core.close_formspec(name, "geoform:world_map")
			return true
		end
	end
	show_map(player)
	return true
end)

core.register_on_joinplayer(function(player)
	if ready then show_huds(player) end
end)

----------------------------------------------------------------------------
-- Wall map: a 2x2 picture on a wall
----------------------------------------------------------------------------
-- An invisible node holds the bottom-left square and carries the selection
-- box over all four; invisible filler nodes keep the other three free; the
-- picture is an upright_sprite entity in front of the wall. Its texture is
-- the map with the owner's fog, baked when it is hung and refreshed when
-- the owner right-clicks it.

local WALL = "geoform:wall_map"
local PART = "geoform:wall_map_part"
local PICTURE = "geoform:wall_map_picture"

-- The four squares of a wall map at anchor pos, facing the wall in
-- direction d (horizontal unit vector): bottom-left, right, top-left,
-- top-right, and the right-hand direction.
local function squares(pos, d)
	local right = vector.new(d.z, 0, -d.x)
	local up = vector.new(0, 1, 0)
	return {pos, pos + right, pos + up, pos + right + up}, right
end

local function wall_dir(param2)
	return core.facedir_to_dir(param2 % 4)
end

local function picture_texture(meta)
	local fog = meta:get_string("fog")
	return fog ~= "" and TEX .. "^(" .. fog .. ")" or TEX
end

local function find_pictures(pos)
	local d = wall_dir(core.get_node(pos).param2)
	local _, right = squares(pos, d)
	local centre = pos + right * 0.5 + vector.new(0, 0.5, 0) + d * 0.47
	local found = {}
	for _, obj in ipairs(core.get_objects_inside_radius(centre, 0.3)) do
		local ent = obj:get_luaentity()
		if ent and ent.name == PICTURE then found[#found + 1] = obj end
	end
	return found, centre, d
end

local function ensure_picture(pos)
	local node = core.get_node(pos)
	if node.name ~= WALL then return end
	local found, centre, d = find_pictures(pos)
	local tex = picture_texture(core.get_meta(pos))
	local obj = found[1]
	if not obj then
		obj = core.add_entity(centre, PICTURE, core.serialize({anchor = pos}))
		if not obj then return end
	end
	obj:set_yaw(core.dir_to_yaw(-d))
	-- (2 x 2 nodes, or narrower or lower to keep the world's shape)
	local vw, vh = 2, 2
	if MAP_H and MAP_H > MAP_PX then vw = 2 * MAP_PX / MAP_H
	elseif MAP_H then vh = 2 * MAP_H / MAP_PX end
	obj:set_properties({textures = {tex, tex}, visual_size = {x = vw, y = vh}})
end

local function remove_pictures(pos)
	for _, obj in ipairs((find_pictures(pos))) do obj:remove() end
end

-- The owner's explored area as the picture's fog ("" for admins).
local function owner_fog(player)
	local name = player:get_player_name()
	explore(player)
	if core.check_player_privs(name, {server = true}) then return "" end
	return fog_texture(name)
end

local function hang(itemstack, placer, pointed)
	local under, above = pointed.under, pointed.above
	local d = vector.subtract(under, above)
	if d.y ~= 0 then return false end
	local name = placer:get_player_name()
	local list = squares(above, d)
	for _, p in ipairs(list) do
		local def = core.registered_nodes[core.get_node(p).name]
		if not def or not def.buildable_to then
			core.chat_send_player(name, "A wall map needs a free space two blocks wide and two high.")
			return false
		end
		if core.is_protected(p, name) then
			core.record_protection_violation(p, name)
			return false
		end
	end
	core.set_node(list[1], {name = WALL, param2 = core.dir_to_facedir(d)})
	for k = 2, 4 do core.set_node(list[k], {name = PART}) end
	local meta = core.get_meta(list[1])
	meta:set_string("owner", name)
	meta:set_string("fog", owner_fog(placer))
	meta:set_string("infotext", ("World map (%s)"):format(name))
	ensure_picture(list[1])
	if not core.is_creative_enabled(name) then itemstack:take_item() end
	return true
end

core.register_node(":" .. WALL, {
	description = "World Map (on a wall)",
	drawtype = "airlike",
	paramtype = "light",
	paramtype2 = "facedir",
	sunlight_propagates = true,
	walkable = false,
	floodable = false,
	selection_box = {type = "fixed", fixed = {-0.5, -0.5, 0.4375, 1.5, 1.5, 0.5}},
	groups = {dig_immediate = 2, not_in_creative_inventory = 1},
	drop = "geoform:world_map",
	on_rightclick = function(pos, node, clicker, itemstack)
		if not clicker or not clicker:is_player() then return itemstack end
		if clicker:get_player_name() == core.get_meta(pos):get_string("owner") then
			core.get_meta(pos):set_string("fog", owner_fog(clicker))
		end
		ensure_picture(pos)
		show_map(clicker)
		return itemstack
	end,
	on_destruct = function(pos)
		remove_pictures(pos)
		local list = squares(pos, wall_dir(core.get_node(pos).param2))
		for k = 2, 4 do
			if core.get_node(list[k]).name == PART then core.remove_node(list[k]) end
		end
	end,
})

core.register_node(":" .. PART, {
	description = "World Map (on a wall, part)",
	drawtype = "airlike",
	paramtype = "light",
	sunlight_propagates = true,
	walkable = false,
	pointable = false,
	diggable = false,
	buildable_to = false,
	floodable = false,
	groups = {not_in_creative_inventory = 1},
	drop = "",
})

core.register_entity(":" .. PICTURE, {
	initial_properties = {
		visual = "upright_sprite",
		visual_size = {x = 2, y = 2},
		textures = {TEX, TEX},
		physical = false,
		collide_with_objects = false,
		pointable = false,
		static_save = true,
	},
	on_activate = function(self, staticdata)
		local data = core.deserialize(staticdata or "") or {}
		self.anchor = data.anchor and vector.new(data.anchor)
		local name = self.anchor and core.get_node(self.anchor).name
		-- gone when its wall map is (left alone while that is not loaded)
		if not self.anchor or (name ~= WALL and name ~= "ignore") then
			self.object:remove()
			return
		end
		if name == WALL then
			-- only one picture per wall map
			for _, obj in ipairs((find_pictures(self.anchor))) do
				if obj ~= self.object then self.object:remove(); return end
			end
			self.object:set_properties({textures = {picture_texture(core.get_meta(self.anchor))}})
		end
	end,
	get_staticdata = function(self)
		return core.serialize({anchor = self.anchor})
	end,
})

-- A picture lost while its wall map stayed (for example an unloaded block)
-- comes back when the wall map is loaded again.
core.register_lbm({
	label = "Restore wall map pictures",
	name = ":geoform:wall_map_picture",
	nodenames = {WALL},
	run_at_every_load = true,
	action = function(pos)
		core.after(1, ensure_picture, pos)
	end,
})

-- Inventory image: a map folded in three (the middle panel turned away,
-- in shade): an island with a river, a trail and a red mark, lit from
-- the top left. Drawn here so the mod ships no textures.
local function icon()
	local P = {
		"................",
		"aaaaaa....aaaaaa",
		"abbbbbccccbbbbba",
		"abdeffggggfeddha",
		"abefiijjjjkfedha",
		"abfiikjjmmnknfha",
		"abfiokmmmjonkfha",
		"abfkokmmmmnknfha",
		"abfikkqmqmkkrfha",
		"abefkkmummkrfeha",
		"abdefrjummrfedha",
		"abddefvuuvfeddha",
		"abhhhhwuuxhhhhha",
		"aaaaaayyyyaaaaaa",
		"......cccc......",
		"................",
	}
	local C = {["."] = "\0\0\0\0",
		a = "\66\40\28\255", b = "\240\222\172\255", c = "\52\30\22\255",
		d = "\72\136\206\255", e = "\104\172\226\255", f = "\226\204\132\255",
		g = "\196\170\118\255", h = "\208\178\122\255", i = "\158\210\104\255",
		j = "\106\158\76\255", k = "\122\182\82\255", m = "\84\136\64\255",
		n = "\220\48\44\255", o = "\150\96\60\255", q = "\116\72\46\255",
		r = "\82\140\66\255", u = "\48\94\164\255", v = "\58\100\54\255",
		w = "\184\158\96\255", x = "\70\124\186\255", y = "\168\136\90\255"}
	local px = {}
	for _, row in ipairs(P) do
		for c in row:gmatch(".") do px[#px + 1] = C[c] end
	end
	return "[png:" .. core.encode_base64(core.encode_png(16, 16, table.concat(px)))
end

core.register_craftitem(":geoform:world_map", {
	description = "World Map\nShows the whole world and where you are.\nSneak-place it on a wall to hang it there.",
	inventory_image = icon(),
	stack_max = 1,
	groups = {flammable = 3},
	on_use = function(itemstack, user)
		if user and user:is_player() then show_map(user) end
		return itemstack
	end,
	on_secondary_use = function(itemstack, user)
		if user and user:is_player() then show_map(user) end
		return itemstack
	end,
	-- sneak + place on a wall: hang it there; otherwise right-click the
	-- node as usual (doors, chests, wall maps) or open the map
	on_place = function(itemstack, placer, pointed)
		if not placer or not placer:is_player() then return itemstack end
		local sneak = placer:get_player_control().sneak
		if sneak and pointed.type == "node" then
			if hang(itemstack, placer, pointed) then return itemstack end
		end
		if not sneak and pointed.type == "node" then
			local node = core.get_node(pointed.under)
			local def = core.registered_nodes[node.name]
			if def and def.on_rightclick then
				return def.on_rightclick(pointed.under, node, placer, itemstack, pointed) or itemstack
			end
		end
		show_map(placer)
		return itemstack
	end,
})

-- Eight paper around something that points the way.
core.register_on_mods_loaded(function()
	local function have(n) return core.registered_items[n] ~= nil end
	local paper = have("default:paper") and "default:paper" or have("mcl_core:paper") and "mcl_core:paper"
	local core_item
	for _, n in ipairs({"default:mese_crystal_fragment", "mcl_compass:compass",
			"mesecons:redstone", "default:steel_ingot", "mcl_core:iron_ingot"}) do
		if have(n) then core_item = n; break end
	end
	if paper and core_item then
		core.register_craft({
			output = "geoform:world_map",
			recipe = {
				{paper, paper, paper},
				{paper, core_item, paper},
				{paper, paper, paper},
			},
		})
	end
end)

----------------------------------------------------------------------------
-- Startup: draw (or load) the map once the grid is ready
----------------------------------------------------------------------------

core.register_on_mods_loaded(function()
	local maps, meta = geoform.maps, geoform.meta
	if not maps or not meta then return end
	X, Z, blocksize = meta.X, meta.Y, meta.blocksize or geoform.settings.blocksize
	MAP_H = floor(MAP_PX * Z / X + 0.5)
	local S = geoform.settings
	offx = S.center and blocksize * X / 2 or 0
	offz = S.center and blocksize * Z / 2 or 0
	datapath = geoform.datapath
	local path = datapath .. CACHE
	local f = io.open(path, "rb")
	if f then
		f:close()
	else
		local t0 = core.get_us_time()
		core.mkdir(datapath)
		core.safe_file_write(path, render(maps, meta))
		core.log("action", ("[geoform] World map drawn (%.1f s)"):format((core.get_us_time() - t0) / 1e6))
	end
	core.dynamic_add_media({filename = TEX, filepath = path})
	ready = true
	local ppath = datapath .. PLATE_CACHE
	f = io.open(ppath, "rb")
	if f then
		f:close()
		plates_ready = true
	else
		local png = render_plates(maps, meta)
		if png then
			core.safe_file_write(ppath, png)
			plates_ready = true
		end
	end
	if plates_ready then core.dynamic_add_media({filename = PLATE_TEX, filepath = ppath}) end
	-- the history strip (worlds made since the time-lapse was recorded)
	local hpath = datapath .. HIST_CACHE
	local hinfo = datapath .. HIST_CACHE .. ".json"
	f = io.open(hinfo, "r")
	if f then
		hist = core.parse_json(f:read("*a"))
		f:close()
	else
		local t0 = core.get_us_time()
		local png, nf, w, h = render_history(maps)
		if png then
			core.safe_file_write(hpath, png)
			hist = {frames = nf, w = w, h = h}
			core.safe_file_write(hinfo, core.write_json(hist))
			core.log("action", ("[geoform] World map history drawn (%d frames, %.1f s)")
				:format(nf, (core.get_us_time() - t0) / 1e6))
		end
	end
	if hist then core.dynamic_add_media({filename = HIST_TEX, filepath = hpath}) end
end)

local timer = 0
core.register_globalstep(function(dtime)
	if not ready then return end
	timer = timer + dtime
	if timer < 3 then return end
	timer = 0
	for _, player in ipairs(core.get_connected_players()) do
		explore(player)
	end
end)

core.register_on_leaveplayer(function(player)
	local name = player:get_player_name()
	masks[name], views[name] = nil, nil
	picks[name], chosen[name], huds[name] = nil, nil, nil
end)
