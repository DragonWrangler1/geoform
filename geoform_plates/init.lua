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

-- The stages of the plate cycle (history layout with a cycle): the cycle
-- length in seeds and a list of {from, name}, from = the fraction of the
-- cycle where the stage starts; or nil. The cycle starts with a
-- supercontinent rifting; halfway the continents are furthest apart; then
-- the oceans close and they gather again.
local STAGES = {
	{0, "A supercontinent rifting apart"},
	{0.05, "Continents drifting apart"},
	{0.42, "Continents at their furthest apart"},
	{0.58, "Oceans closing, continents converging"},
	{0.9, "A new supercontinent forming"},
}
function geoform.plate_cycle()
	local cycle = geoform.settings.cycle_length or 0
	if W.continent_layout ~= "history" or cycle <= 0 then return nil end
	return math.max(cycle, 500), STAGES
end

-- Where the world is in the plate cycle: a short description and the
-- fraction of the cycle gone (0..1), or nil.
function geoform.plate_phase()
	local cycle = geoform.plate_cycle()
	if not cycle then return nil end
	local cy = cycle / 1000
	local h = (geoform.settings.age % cy) / cy
	local name = STAGES[1][2]
	for _, s in ipairs(STAGES) do
		if h >= s[1] then name = s[2] end
	end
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
