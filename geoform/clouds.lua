-- geoform/clouds.lua
-- Cloud base at a height that suits the world's relief. With the tallest
-- summits standing for the highest mountains on Earth, a cloud base of
-- about 2.5 km is near a third of their height: hills and most ranges stay
-- below the clouds, the high peaks rise through them. The engine default
-- (120) is far lower than that, so clouds would cut through the hills.
-- geoform_cloud_height: 0 = automatic, -1 = leave the clouds alone,
-- anything else is the cloud base y.

local CONF = dofile(geoform.modpath .. "/conf.lua")
local wanted = tonumber(CONF.get("cloud_height")) or 0
if wanted < 0 then return end

local SHARE = 1 / 3   -- cloud base as a share of the tallest summit
local LOWEST = 120    -- never below the engine default

local height

-- Highest ground in the grid (the elevation map is big-endian signed
-- 16-bit, one value per cell).
local function highest(dem)
	local sbyte = string.byte
	local top = -32768
	for o = 1, #dem - 1, 2 do
		local a, b = sbyte(dem, o, o + 1)
		local n = a * 256 + b
		if n < 32768 and n > top then top = n end
	end
	return top
end

core.register_on_mods_loaded(function()
	if wanted > 0 then
		height = wanted
		return
	end
	local maps = geoform.maps
	if not maps or not maps.dem then return end
	local top = highest(maps.dem)
	local sea = geoform.settings.sea_level or 1
	height = math.max(LOWEST, math.floor(sea + (top - sea) * SHARE + 0.5))
	core.log("action", ("[geoform] Cloud base at y = %d (tallest summit %d)"):format(height, top))
end)

core.register_on_joinplayer(function(player)
	if height then player:set_clouds({height = height}) end
end)
