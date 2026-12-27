-- geoform_snow, in the mapgen threads: snow by climate. Patchy from heat 34
-- down, full below 24 (heat after the drop with altitude), more on slopes
-- facing north. It lies on open ground and grass, which it covers; the
-- soil under it turns to dirt with snow.

local G = geoform.mapgen
local rnd, floor = G.rnd, math.floor
local c_air = core.CONTENT_AIR
local c_snow, c_dsnow
local TURNS -- ground that turns to dirt with snow under the snow
local ready = false

local function resolve()
	ready = true
	local function id(n) return core.registered_nodes[n] and core.get_content_id(n) end
	c_snow, c_dsnow = id("default:snow"), id("default:dirt_with_snow")
	TURNS = {}
	for _, n in ipairs({"default:dirt_with_coniferous_litter", "default:dirt_with_rainforest_litter",
			"default:dirt"}) do
		local c = id(n)
		if c then TURNS[c] = true end
	end
end

-- Value noise, 0..1, on a lattice of `cell` nodes (patchy snow).
local function vnoise(x, z, cell, k)
	local fx, fz = x / cell, z / cell
	local x0, z0 = floor(fx), floor(fz)
	local tx, tz = fx - x0, fz - z0
	tx, tz = tx * tx * (3 - 2 * tx), tz * tz * (3 - 2 * tz)
	local a, b = rnd(x0, z0, k), rnd(x0 + 1, z0, k)
	local c, d = rnd(x0, z0 + 1, k), rnd(x0 + 1, z0 + 1, k)
	return (a + (b - a) * tx) * (1 - tz) + (c + (d - c) * tx) * tz
end

G.register_surface_pass(function(ctx)
	local HEAT = ctx.heat
	if not HEAT then return end
	if not ready then resolve() end
	if not c_snow then return end
	local data, minp, maxp, emin, emax = ctx.data, ctx.minp, ctx.maxp, ctx.emin, ctx.emax
	local ystride, zstride, sx = ctx.ystride, ctx.zstride, ctx.sx
	local TOP, WL, TID = ctx.top, ctx.water, ctx.tinted
	local ex, ey, ez = emin.x, emin.y, emin.z
	local ci = 0
	for z = minp.z, maxp.z do
		for x = minp.x, maxp.x do
			ci = ci + 1
			local top, heat = TOP[ci], HEAT[ci]
			if heat and heat < 34 and top >= minp.y - 1 and top < emax.y and WL[ci] <= top then
				-- north-facing slopes (ground falling towards +z) are colder
				local zn = z < maxp.z and TOP[ci + sx] or top
				local zs = z > minp.z and TOP[ci - sx] or top
				local a = (zn - zs) * 1.5
				heat = heat + (a > 8 and 8 or a < -8 and -8 or a)
				local p = (34 - heat) / 10
				if p > 0 and vnoise(x, z, 7, 71) * 0.8 + rnd(x, z, 72) * 0.2 < p then
					local v = (z - ez) * zstride + (x - ex) + 1 + (top - ey) * ystride
					local u = v + ystride
					local cu = data[u]
					if cu == c_air or TID[cu] then
						local cv = data[v]
						if TID[cv] or TURNS[cv] then
							data[v] = c_dsnow or cv
							data[u] = c_snow
						elseif cv ~= c_air and cv ~= c_snow and cv ~= c_dsnow then
							data[u] = c_snow
						end
					end
				end
			end
		end
	end
end)
