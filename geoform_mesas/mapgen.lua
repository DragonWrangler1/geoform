-- geoform_mesas, in the mapgen threads: mesas and buttes (mesas.lua).

local modpath = core.ipc_get("geoform_mesas:modpath")
local passes = dofile(modpath .. "/passes.lua")(modpath)
geoform.mapgen.register_stream_pass(function(G) return passes(G)[1] end, "base")
geoform.mapgen.register_stream_pass(function(G) return passes(G)[2] end, "relief", 20)
