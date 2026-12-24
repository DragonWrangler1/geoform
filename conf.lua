-- geoform/conf.lua
-- Global (minetest.conf) settings of the mod: geoform_<name>, or the name
-- it had before the mod was renamed (tectonic_rivers_<name>), so existing
-- configurations keep working.

local C = {}

function C.get(name)
	local v = core.settings:get("geoform_" .. name)
	if v == nil then v = core.settings:get("tectonic_rivers_" .. name) end
	return v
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
