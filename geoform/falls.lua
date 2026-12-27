-- geoform/falls.lua
-- Mist and sound at waterfalls. The mapgen reports the foot of each fall
-- it makes (gennotify "geoform:falls"); they are kept in mod storage per
-- 80-node chunk. Every couple of seconds each player gets drifting spray
-- and a looping roar from the nearest falls around them, louder and
-- bigger for taller falls.

local CONF = dofile(geoform.modpath .. "/conf.lua")
if not CONF.get_bool("waterfall_effects", true) then return end

local floor, min, max, sqrt = math.floor, math.min, math.max, math.sqrt
local storage = core.get_mod_storage()

local RANGE = 48     -- effects for falls within this distance
local MAXN = 6       -- nearest falls per player
local CHUNK = 80
local SOUND = "geoform_waterfall"

core.set_gen_notify({custom = true}, nil, {"geoform:falls"})

local function chunk_key(x, y, z)
	return floor(x / CHUNK) .. "," .. floor(y / CHUNK) .. "," .. floor(z / CHUNK)
end

local cache = {} -- chunk key -> list of falls (false: none)

local function chunk_falls(key)
	local c = cache[key]
	if c == nil then
		local s = storage:get_string(key)
		c = s ~= "" and core.deserialize(s) or false
		cache[key] = c
	end
	return c
end

core.register_on_generated(function(minp)
	local gn = core.get_mapgen_object("gennotify")
	local list = gn and gn.custom and gn.custom["geoform:falls"]
	if not list or #list == 0 then return end
	local key = chunk_key(minp.x, minp.y, minp.z)
	storage:set_string(key, core.serialize(list))
	cache[key] = list
end)

-- Soft white puff for the spray, drawn here so the mod ships no textures.
local MIST
do
	local N = 16
	local px = {}
	for y = 0, N - 1 do
		for x = 0, N - 1 do
			local dx, dy = (x + 0.5) / N * 2 - 1, (y + 0.5) / N * 2 - 1
			local a = max(0, 1 - sqrt(dx * dx + dy * dy))
			a = floor(a * a * 200)
			px[#px + 1] = string.char(235, 242, 250, a)
		end
	end
	MIST = "[png:" .. core.encode_base64(core.encode_png(N, N, table.concat(px)))
end

local playing = {} -- player name -> {fall key -> sound handle}

local function effects(player)
	local name = player:get_player_name()
	local pos = player:get_pos()
	-- falls in the chunks around the player
	local near = {}
	for dz = -1, 1 do
		for dy = -1, 1 do
			for dx = -1, 1 do
				local list = chunk_falls(chunk_key(pos.x + dx * CHUNK, pos.y + dy * CHUNK,
					pos.z + dz * CHUNK))
				if list then
					for _, f in ipairs(list) do
						local ddx, ddy, ddz = f.x - pos.x, f.y - pos.y, f.z - pos.z
						local d = sqrt(ddx * ddx + ddy * ddy + ddz * ddz)
						if d < RANGE then near[#near + 1] = {f = f, d = d} end
					end
				end
			end
		end
	end
	table.sort(near, function(a, b) return a.d < b.d end)
	local snd = playing[name] or {}
	playing[name] = snd
	local keep = {}
	for k = 1, min(#near, MAXN) do
		local f = near[k].f
		local h = f.h
		local key = f.x .. "," .. f.y .. "," .. f.z
		keep[key] = true
		-- spray rising from the plunge pool, more for taller falls
		local r = min(1.5 + h * 0.12, 4)
		core.add_particlespawner({
			amount = floor(min(10 + h * 2, 60)),
			time = 2.2,
			minpos = {x = f.x - r, y = f.y + 0.5, z = f.z - r},
			maxpos = {x = f.x + r, y = f.y + 1.5 + min(h * 0.3, 5), z = f.z + r},
			minvel = {x = -0.6, y = 0.2, z = -0.6},
			maxvel = {x = 0.6, y = 1.2, z = 0.6},
			minacc = {x = 0, y = -0.05, z = 0},
			maxacc = {x = 0, y = 0.1, z = 0},
			minexptime = 1.5,
			maxexptime = 3.5,
			minsize = 4,
			maxsize = 4 + min(h * 0.4, 8),
			collisiondetection = false,
			texture = MIST,
			playername = name,
		})
		if not snd[key] then
			snd[key] = core.sound_play(SOUND, {
				pos = {x = f.x, y = f.y + 1, z = f.z},
				to_player = name,
				gain = min(0.25 + h * 0.03, 1.0),
				max_hear_distance = RANGE,
				loop = true,
			})
		end
	end
	for key, handle in pairs(snd) do
		if not keep[key] then
			core.sound_fade(handle, 0.5, 0)
			snd[key] = nil
		end
	end
end

local timer = 0
core.register_globalstep(function(dtime)
	timer = timer + dtime
	if timer < 2 then return end
	timer = 0
	for _, player in ipairs(core.get_connected_players()) do
		effects(player)
	end
end)

core.register_on_leaveplayer(function(player)
	local name = player:get_player_name()
	for _, handle in pairs(playing[name] or {}) do core.sound_stop(handle) end
	playing[name] = nil
end)

-- The cache is per session; drop it now and then so it doesn't grow
-- without bound on a long-running server.
local flush = 0
core.register_globalstep(function(dtime)
	flush = flush + dtime
	if flush > 300 then
		flush = 0
		cache = {}
	end
end)
