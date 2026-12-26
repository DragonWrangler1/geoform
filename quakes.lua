-- geoform/quakes.lua
-- Earthquakes on seismic ground: young mountain belts, rifts and volcanic
-- provinces (from the rock provinces, or the plate boundary flags in
-- worlds made before them). Now and then the ground there trembles for a
-- few seconds: the camera shakes, dust puffs up and a low rumble rolls
-- past. A stronger quake sometimes opens a small spring on a hillside
-- nearby. Nothing else is moved or broken.

local CONF = dofile(geoform.modpath .. "/conf.lua")
if not CONF.get_bool("earthquakes", true) then return end

local floor, min, max, random = math.floor, math.min, math.max, math.random

-- mean minutes between quakes for a player standing on the most active
-- ground (less active ground: proportionally rarer)
local INTERVAL = tonumber(CONF.get("quake_interval")) or 30
local SPRINGS = CONF.get_bool("quake_springs", true)
local CHECK = 10 -- seconds between rolls

local G

-- Seismic activity 0..1 at a position.
local function seismic(pos)
	G = G or geoform.grid()
	if G.has_rock() then
		local r = G.rock_at(pos.x, pos.z)
		local prov, strength = r % 8, floor(r / 8) / 31
		if prov == 2 then return 0.3 + 0.7 * strength end -- young belt
		if prov == 4 then return 0.8 end -- rift
		if prov == 5 then return 0.6 end -- volcanic province
		return 0
	end
	local g = G.geo_at(pos.x, pos.z)
	-- volcanic, rift or orogen flags
	return bit.band(g, 1 + 4 + 8) ~= 0 and 0.5 or 0
end

local function first_node(list)
	for _, n in ipairs(list) do
		if core.registered_nodes[n] then return n end
	end
end
local spring_water
local DUST = "[png:" .. core.encode_base64(core.encode_png(2, 2,
	string.rep(string.char(150, 135, 110, 200), 4)))

local shaking = {} -- player name -> {t = seconds left, amp = amplitude, base = {eye offsets}}

-- A small spring: a river water source set into a hillside, where the
-- ground drops away beside it so the water runs off downhill.
local function open_spring(pos, name)
	spring_water = spring_water or first_node({"default:river_water_source",
		"mclx_core:river_water_source", "default:water_source", "mcl_core:water_source"})
	if not spring_water then return end
	for _ = 1, 40 do
		local p = {x = floor(pos.x) + random(-24, 24), y = floor(pos.y) + 6, z = floor(pos.z) + random(-24, 24)}
		-- down to the ground
		local found
		for _ = 1, 20 do
			local n = core.get_node(p).name
			if n == "ignore" then break end
			if n ~= "air" then found = true; break end
			p.y = p.y - 1
		end
		if found then
			local def = core.registered_nodes[core.get_node(p).name]
			local above = core.get_node({x = p.x, y = p.y + 1, z = p.z}).name
			-- solid ground (not water, plants or a build), air above, and
			-- a lower neighbour for the water to run to
			if def and def.walkable and def.is_ground_content ~= false
					and (def.groups.stone or def.groups.soil or def.groups.crumbly)
					and above == "air" and not core.is_protected(p, "") then
				local lower = false
				for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
					local q = {x = p.x + d[1], y = p.y, z = p.z + d[2]}
					if core.get_node(q).name == "air" then lower = true end
				end
				if lower then
					core.set_node(p, {name = spring_water})
					core.log("action", ("[geoform] earthquake opened a spring at %s"):format(
						core.pos_to_string(p)))
					core.chat_send_player(name, "Water has burst from the ground nearby.")
					return
				end
			end
		end
	end
end

local function quake(player, strength)
	local name = player:get_player_name()
	if shaking[name] then return end
	local pos = player:get_pos()
	local mag = 0.6 + strength * (0.5 + random()) -- about 0.6 .. 2.1
	local first, back, front = player:get_eye_offset()
	shaking[name] = {t = 2 + mag * 1.5, amp = 0.6 + mag, base = {first, back, front}}
	core.sound_play("geoform_rumble", {to_player = name, gain = min(0.4 + mag * 0.3, 1.0)}, true)
	core.add_particlespawner({
		amount = floor(30 * mag),
		time = 2,
		minpos = {x = pos.x - 8, y = pos.y - 0.4, z = pos.z - 8},
		maxpos = {x = pos.x + 8, y = pos.y + 0.2, z = pos.z + 8},
		minvel = {x = -0.3, y = 0.3, z = -0.3},
		maxvel = {x = 0.3, y = 1.0, z = 0.3},
		minexptime = 0.8,
		maxexptime = 2,
		minsize = 1,
		maxsize = 3,
		collisiondetection = true,
		texture = DUST,
		playername = name,
	})
	core.log("action", ("[geoform] earthquake (%.1f) at %s"):format(mag, core.pos_to_string(vector.round(pos))))
	if SPRINGS and mag > 1.5 and random() < 0.3 then
		core.after(2, function()
			local p = core.get_player_by_name(name)
			if p then open_spring(p:get_pos(), name) end
		end)
	end
end

local timer = 0
core.register_globalstep(function(dtime)
	-- shaking players
	for name, s in pairs(shaking) do
		local player = core.get_player_by_name(name)
		s.t = s.t - dtime
		if not player then
			shaking[name] = nil
		elseif s.t <= 0 then
			player:set_eye_offset(s.base[1], s.base[2], s.base[3])
			shaking[name] = nil
		else
			local a = s.amp * min(s.t, 1)
			local j = vector.new((random() - 0.5) * a, (random() - 0.5) * a * 0.6, (random() - 0.5) * a)
			player:set_eye_offset(vector.add(s.base[1], j), s.base[2], s.base[3])
		end
	end
	timer = timer + dtime
	if timer < CHECK then return end
	timer = 0
	local chance = CHECK / (INTERVAL * 60)
	for _, player in ipairs(core.get_connected_players()) do
		local s = seismic(player:get_pos())
		if s > 0 and random() < chance * s then quake(player, s) end
	end
end)

core.register_on_leaveplayer(function(player)
	local s = shaking[player:get_player_name()]
	if s then player:set_eye_offset(s.base[1], s.base[2], s.base[3]) end
	shaking[player:get_player_name()] = nil
end)

-- /quake: start one where you stand (for trying it out; needs server).
core.register_chatcommand("quake", {
	description = "Start a small earthquake where you stand",
	privs = {server = true},
	func = function(name)
		local player = core.get_player_by_name(name)
		if not player then return false, "Only in game." end
		quake(player, 1)
		return true
	end,
})
