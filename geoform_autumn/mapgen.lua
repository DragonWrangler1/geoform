-- geoform_autumn, in the mapgen threads: picks an autumn copy for trees in
-- cool country. None turn at heat 62, all of them at heat 42.

local G = geoform.mapgen
local rnd, floor = G.rnd, math.floor
local AUT

G.register_tree_hook(function(key, heat, x, z)
	if not AUT then AUT = core.ipc_get("geoform_autumn:schematics") or {} end
	local aut = AUT[key]
	if not aut then return end
	local p = (62 - heat) / 20
	if p > 0 and rnd(z, x, 65) < p then
		return aut[1 + floor(rnd(x, z, 66) * #aut)]
	end
end)
