-- geoform/conf.lua
-- Global (minetest.conf) settings of the mod: geoform_<name>.

local C = {}

function C.get(name)
	return core.settings:get("geoform_" .. name)
end

function C.get_bool(name, default)
	local v = C.get(name)
	if v == nil then return default end
	return core.is_yes(v)
end

function C.num(name, default)
	return tonumber(C.get(name)) or default
end

return C
