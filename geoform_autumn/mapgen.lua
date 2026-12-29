-- geoform_autumn, in the mapgen threads: picks an autumn copy for trees in
-- cool country. None turn at heat 62, all of them at heat 42. Aspens turn a
-- clone at a time: the clones are the cells of a jittered grid (about
-- CLONE nodes across), and each one turns, and picks its colour, as one.
-- Clones differ in when they turn, so they do it over a wider range of
-- heat (none at 66, all at 36), leaving green ones among the gold.

local G = geoform.mapgen
local rnd, floor = G.rnd, math.floor
local AUT, CLONAL
local CLONE = 36

-- the clone (cell centre) nearest to x, z
local function clone(x, z)
	local gx, gz = floor(x / CLONE), floor(z / CLONE)
	local bx, bz, bd = gx, gz, math.huge
	for cz = gz - 1, gz + 1 do
		for cx = gx - 1, gx + 1 do
			local px = (cx + rnd(cx, cz, 67)) * CLONE
			local pz = (cz + rnd(cz, cx, 68)) * CLONE
			local d = (px - x) ^ 2 + (pz - z) ^ 2
			if d < bd then bx, bz, bd = cx, cz, d end
		end
	end
	return bx, bz
end

G.register_tree_hook(function(key, heat, x, z)
	if not AUT then
		AUT = core.ipc_get("geoform_autumn:schematics") or {}
		CLONAL = core.ipc_get("geoform_autumn:clonal") or {}
	end
	local aut = AUT[key]
	if not aut then return end
	local ncol = CLONAL[key]
	if ncol then
		local cx, cz = clone(x, z)
		if rnd(cz, cx, 69) >= (66 - heat) / 30 then return end
		-- the list holds each colour's shapes in turn
		local per = #aut / ncol
		local c = floor(rnd(cx, cz, 70) * ncol)
		return aut[c * per + 1 + floor(rnd(x, z, 66) * per)]
	end
	local p = (62 - heat) / 20
	if p > 0 and rnd(z, x, 65) < p then
		return aut[1 + floor(rnd(x, z, 66) * #aut)]
	end
end)
