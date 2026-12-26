-- geoform/worldmap.lua
-- World Map item: the whole world drawn from the pregenerated grid
-- (relief shading, seas, lakes, rivers and climate colours), with the
-- holder's position and fog over the parts they have not explored yet.
-- Players with the server privilege see the whole map, without fog.
--
-- The base image is rendered once per world and cached in the world's
-- grid folder; it is sent to clients as media. Exploration is kept per
-- player in a 128x128 bit mask (player meta), and the fog is sent as a
-- small inline [png: texture each time the map is opened.

local CONF = dofile(geoform.modpath .. "/conf.lua")
if not CONF.get_bool("world_map", true) then return end

local floor, min, max = math.floor, math.min, math.max
local sbyte, schar = string.byte, string.char

local MAP_PX = 1024   -- base image size
local FOG_N = 128     -- exploration grid
local REVEAL = 1      -- explored radius around the player, in fog cells
local TEX = "geoform_worldmap.png"
-- cached image in the world's grid folder (renamed whenever the drawing
-- changes, so existing worlds draw it again)
local CACHE = "worldmap_v2.png"

local datapath -- set once the grid is loaded
local ready = false
local X, Z, blocksize, offx, offz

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

-- The fog as an inline texture: parchment over unexplored cells.
local function fog_texture(name)
	local m = masks[name] or {}
	local px = {}
	for row = 0, FOG_N - 1 do
		local z = FOG_N - 1 - row -- north up
		for x = 0, FOG_N - 1 do
			px[#px + 1] = m[z * FOG_N + x + 1] and "\0\0\0\0" or "\218\200\160\242"
		end
	end
	local png = core.encode_png(FOG_N, FOG_N, table.concat(px), 9)
	return "[png:" .. core.encode_base64(png)
end

----------------------------------------------------------------------------
-- Item and formspec
----------------------------------------------------------------------------

local zoomed = {} -- player name -> true when showing the region view

local function show_map(player)
	local name = player:get_player_name()
	if not ready then
		core.chat_send_player(name, "The world map is still being drawn.")
		return
	end
	explore(player)
	local pos = player:get_pos()
	local u = (pos.x + offx) / (X * blocksize)
	local v = 1 - (pos.z + offz) / (Z * blocksize)
	u, v = min(max(u, 0), 1), min(max(v, 0), 1)
	-- (server admins see it all; their exploration is still recorded)
	local full = core.check_player_privs(name, {server = true})
	local base, fog = TEX, not full and fog_texture(name) or nil
	local zoom = zoomed[name]
	local mu, mv = u, v
	if zoom then
		-- one tile of a 4x4 sheet, the one the player is in
		local tx, ty = min(floor(u * 4), 3), min(floor(v * 4), 3)
		local sheet = ("^[sheet:4x4:%d,%d"):format(tx, ty)
		base = TEX .. sheet
		if fog then fog = "(" .. fog .. ")" .. sheet end
		mu, mv = u * 4 - tx, v * 4 - ty
	end
	local S0, size = 0.3, 11.4
	local mx, my = S0 + mu * size, S0 + mv * size
	local fs = {
		"formspec_version[4]",
		"size[12,13]",
		"bgcolor[#00000088;true]",
		"box[0.2,0.2;11.6,11.6;#4a3b28]",
		("image[%f,%f;%f,%f;%s]"):format(S0, S0, size, size, core.formspec_escape(base)),
		fog and ("image[%f,%f;%f,%f;%s]"):format(S0, S0, size, size, core.formspec_escape(fog)) or "",
		("box[%f,%f;0.24,0.24;#000000]"):format(mx - 0.12, my - 0.12),
		("box[%f,%f;0.16,0.16;#ff3030]"):format(mx - 0.08, my - 0.08),
		("label[0.3,12.2;%s]"):format(core.formspec_escape(
			("Position %d, %d (height %d)"):format(pos.x, pos.z, pos.y))),
		("button[7.4,11.95;2.2,0.8;zoom;%s]"):format(zoom and "World" or "Region"),
		"button_exit[9.8,11.95;2,0.8;close;Close]",
	}
	core.show_formspec(name, "geoform:world_map", table.concat(fs))
end

core.register_on_player_receive_fields(function(player, formname, fields)
	if formname ~= "geoform:world_map" then return end
	if fields.zoom then
		local name = player:get_player_name()
		zoomed[name] = not zoomed[name] or nil
		show_map(player)
	end
	return true
end)

-- Inventory image: a little folded map, drawn here so the mod ships no
-- textures.
local function icon()
	local P = {
		"................",
		"..pppppppppppp..",
		".pggggbbbbgggggp",
		".pgggbbbbbbgggp.",
		".pggggbbbbggggp.",
		".pgsgggbbgggggp.",
		".pgsssggbggrggp.",
		".pggsgggbgrrrgp.",
		".pgggggbbggrggp.",
		".pggggbbgggggp..",
		".pgggbbggggggp..",
		".pgggbggsssggp..",
		".pggbbgggssgggp.",
		".pgbbggggggggp..",
		"..pppppppppppp..",
		"................",
	}
	local C = {["."] = "\0\0\0\0", p = "\120\90\50\255", g = "\120\170\90\255",
		b = "\70\130\210\255", s = "\214\190\136\255", r = "\230\60\50\255"}
	local px = {}
	for _, row in ipairs(P) do
		for c in row:gmatch(".") do px[#px + 1] = C[c] end
	end
	return "[png:" .. core.encode_base64(core.encode_png(16, 16, table.concat(px)))
end

core.register_craftitem("geoform:world_map", {
	description = "World Map\nShows the whole world and where you are.",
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
	masks[player:get_player_name()] = nil
	zoomed[player:get_player_name()] = nil
end)
