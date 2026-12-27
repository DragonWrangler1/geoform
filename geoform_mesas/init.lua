-- geoform_mesas: flat-topped mesas and buttes with banded cliffs in hot
-- deserts (mesas.lua). Applied per column, in the server's copy of the
-- grid and in each mapgen thread's. Needs a game with a desert stone biome
-- and a world with climate maps (geoform_climate).

local modpath = core.get_modpath("geoform_mesas")
local passes = dofile(modpath .. "/passes.lua")(modpath)
geoform.register_stream_pass(function(G) return passes(G)[1] end, "base")
geoform.register_stream_pass(function(G) return passes(G)[2] end, "relief", 20)
core.ipc_set("geoform_mesas:modpath", modpath)
core.register_mapgen_script(modpath .. "/mapgen.lua")
