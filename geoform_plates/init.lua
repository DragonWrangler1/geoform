-- geoform_plates: plate tectonics, the terrain source for new worlds
-- (tectonics.lua, with the supercontinent history in history.lua). It sets
-- up the crust, the uplift at plate boundaries and inside the plates,
-- volcanoes, plains and old hill country; Geoform then erodes it into the
-- landscape. Existing worlds keep their grid and do not need this mod.

local tectonics = dofile(core.get_modpath("geoform_plates") .. "/tectonics.lua")

-- Settings kept fixed per world (they shape the grid).
local W = {
	plates = geoform.world_setting("plates", 40),
	continental_fraction = geoform.world_setting("continental_fraction", 0.45),
	continent_layout = geoform.world_setting("continent_layout", "history"),
	continents = geoform.world_setting("continents", 0),
	islands = geoform.world_setting("islands", 1.0),
	hotspots = geoform.world_setting("hotspots", 12),
	plains = geoform.world_setting("plains", 0.0),
	relict_hills = geoform.world_setting("relict_hills", 0.0),
}

-- Where the world is in the plate cycle (history layout with a cycle):
-- a short description and the fraction of the cycle gone (0..1), or nil.
-- The cycle starts with a supercontinent rifting; halfway the continents
-- are furthest apart; then the oceans close and they gather again.
function geoform.plate_phase()
	local S = geoform.settings
	local cy = (S.cycle_length or 0) / 1000
	if W.continent_layout ~= "history" or cy <= 0 then return nil end
	cy = math.max(cy, 0.5)
	local h = (S.age % cy) / cy
	local name
	if h < 0.05 then name = "A supercontinent rifting apart"
	elseif h < 0.42 then name = "Continents drifting apart"
	elseif h < 0.58 then name = "Continents at their furthest apart"
	elseif h < 0.9 then name = "Oceans closing, continents converging"
	else name = "A new supercontinent forming" end
	return name, h
end

geoform.register_terrain_source({
	name = "tectonics",
	generate = function(ctx)
		return tectonics.generate({
			seed = ctx.seed, X = ctx.X, Y = ctx.Y, cell = ctx.cell, vscale = ctx.vscale,
			nplates = W.plates, relief_scale = ctx.relief_scale,
			continental = W.continental_fraction,
			hotspots = W.hotspots, plains = W.plains, relict_hills = W.relict_hills,
			layout = W.continent_layout, continents = W.continents, islands = W.islands,
			age = ctx.age, planet = ctx.planet,
			cycle = ctx.cycle,
			log = ctx.log,
		})
	end,
})
