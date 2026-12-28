-- geoform_climate: climate from geography (climate.lua). At pregeneration
-- it works out the prevailing wind, rainfall with rain shadows (which
-- weights the rivers, and so erosion, at every step), and biome heat and
-- humidity. Geoform saves them with the world grid; the mapgen takes biome
-- heat and humidity from them. Without this mod rain is even and biomes
-- follow the game's heat/humidity noise.

local climate = dofile(core.get_modpath("geoform_climate") .. "/climate.lua")

-- Settings kept fixed per world (they shape the grid).
local wind_direction = geoform.world_setting("wind_direction", -1)
local heat_mean = geoform.world_setting("heat_mean", 50)
local heat_gradient = geoform.world_setting("heat_gradient", 80)
-- the wind always blows from the west; north of the equator moisture also
-- comes from the south-west, south of it from the north-west
local westerlies = geoform.world_setting("westerlies", true)

geoform.register_climate_model({
	start = function(ctx)
		local S = ctx.settings
		local wind = wind_direction
		if wind < 0 then wind = math.random() * 360 end
		-- (westerlies: always from the west; the random draw above is
		-- still made, so the random numbers used later stay the same)
		if westerlies then wind = 270 end
		local cp = {
			wind_from = wind, cell = S.blocksize, seed = ctx.seed,
			inland_loss = 0.12, sea_recovery = 0.7, orographic = 0.004 / S.vscale,
			lee_drying = 300 * S.vscale, min_rain = 0.08, land_recycling = 0.08,
			heat_mean = heat_mean, heat_gradient = heat_gradient, heat_variation = 16,
			polar = true,
			westerlies = westerlies, secondary_rain = 0.7, polar_rain = 0.6,
		}
		ctx.log(("climate: prevailing wind from %d degrees%s"):format(math.floor(wind + 0.5),
			westerlies and ", with moisture from the south-west (north) and north-west (south),"
			.. " and from the polar seas towards the poles" or ""))
		return {
			wind_from = wind,
			rain = function(dem, sea, prev) return climate.rain(dem, sea, cp, prev) end,
			biome_maps = function(dem, rain, sea) return climate.biome_maps(dem, rain, sea, cp) end,
			finish = climate.finish,
		}
	end,
})
