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

geoform.register_terrain_source({
	name = "tectonics",
	generate = function(ctx)
		return tectonics.generate({
			seed = ctx.seed, X = ctx.X, Y = ctx.Y, cell = ctx.cell, vscale = ctx.vscale,
			nplates = W.plates, relief_scale = ctx.relief_scale,
			continental = W.continental_fraction,
			hotspots = W.hotspots, plains = W.plains, relict_hills = W.relict_hills,
			layout = W.continent_layout, continents = W.continents, islands = W.islands,
			age = ctx.age,
			cycle = ctx.cycle,
			log = ctx.log,
		})
	end,
})
