-- geoform_mesas: the two stream passes of one copy of the world grid
-- (mesas.lua), shared by both registrations.

return function(modpath)
	local make = dofile(modpath .. "/mesas.lua")
	local cache = setmetatable({}, {__mode = "k"})
	return function(G)
		local p = cache[G]
		if not p then
			p = {make(G)}
			cache[G] = p
		end
		return p
	end
end
