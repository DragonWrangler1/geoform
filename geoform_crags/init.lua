-- geoform_crags: jagged crags on high ground (crags.lua). At pregeneration
-- the grid gets a crag map: where the mountains are young (active plate
-- boundaries are still raising them) and high enough for glaciers to carve
-- them into aretes and horns. The crags themselves are added per column, in
-- the server's copy of the grid and in each mapgen thread's.

local modpath = core.get_modpath("geoform_crags")
-- crag height: 1.0 = up to about 70 nodes; 0 = none
local amount = geoform.world_setting("crags", 1.0)
if amount <= 0 then return end

local function smoothstep(a, b, x)
	local t = (x - a) / (b - a)
	if t < 0 then t = 0 elseif t > 1 then t = 1 end
	return t * t * (3 - 2 * t)
end

-- The crag map: 0..255 per cell.
geoform.register_pregen_step("crag_map", "maps", function(ctx)
	local S = ctx.settings
	local RS = S.relief_scale * S.vscale
	local active, intra, heat0, chill = ctx.active, ctx.intra, ctx.heat, ctx.chill
	local mdem, tgeo = ctx.model.dem, ctx.geo
	local crag = {}
	for i = 1, ctx.X * ctx.Y do
		local up = smoothstep(40, 280, (active[i] + 0.5 * intra[i]) / RS)
		local g = 0
		if heat0 then
			local ela = S.sea_level + (heat0[i] - 20) / chill
			g = smoothstep(ela - 150 * S.vscale, ela + 50 * S.vscale, mdem[i])
		end
		local c = up * (0.3 + 0.7 * g)
		if bit.band(tgeo[i], 2) ~= 0 then c = 0 end -- young volcano cones
		crag[i] = math.floor(c * 255 + 0.5)
	end
	ctx.maps.crag = ctx.pack(crag, 1, false)
end)

local make = dofile(modpath .. "/crags.lua")
geoform.register_stream_pass(function(G) return make(G, amount) end, "relief", 10)
core.ipc_set("geoform_crags:modpath", modpath)
core.ipc_set("geoform_crags:amount", amount)
core.register_mapgen_script(modpath .. "/mapgen.lua")
