-- geoform/giants.lua
-- Giant trees that do not fit in the area being generated (schematics at
-- least 32 nodes tall, such as the biome palette's old-growth spruce,
-- rooted near the top of their chunk). The mapgen reports them (gennotify
-- "geoform:giants") instead of placing them; here the area the tree needs
-- is generated first, then the tree is placed whole, so no later mapgen
-- run can overwrite its top. Trees waiting for that are kept in mod
-- storage, so a restart does not lose them.

local storage = core.get_mod_storage()

core.set_gen_notify({custom = true}, nil, {"geoform:giants"})

local pending = core.deserialize(storage:get_string("giants")) or {}
local dirty = false

local function save()
	if not dirty then return end
	dirty = false
	storage:set_string("giants", core.serialize(pending))
end

local function grow(key, t)
	local p1 = {x = t.x - t.r, y = t.y, z = t.z - t.r}
	local p2 = {x = t.x + t.r, y = t.y + t.h, z = t.z + t.r}
	core.emerge_area(p1, p2, function(_, _, remaining)
		if remaining > 0 or not pending[key] then return end
		core.place_schematic({x = t.x, y = t.y, z = t.z}, t.s, t.rot, nil, t.force, t.flags)
		pending[key] = nil
		dirty = true
		save()
	end)
end

core.register_on_generated(function()
	local gn = core.get_mapgen_object("gennotify")
	local list = gn and gn.custom and gn.custom["geoform:giants"]
	if not list then return end
	for _, t in ipairs(list) do
		local key = t.x .. "," .. t.y .. "," .. t.z
		if not pending[key] then
			pending[key] = t
			dirty = true
			grow(key, t)
		end
	end
	save()
end)

-- trees still waiting from the last session
core.after(3, function()
	for key, t in pairs(pending) do grow(key, t) end
end)
