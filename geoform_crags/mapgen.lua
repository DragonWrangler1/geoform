-- geoform_crags, in the mapgen threads: crags (crags.lua).

local make = dofile(core.ipc_get("geoform_crags:modpath") .. "/crags.lua")
local amount = core.ipc_get("geoform_crags:amount")
geoform.mapgen.register_stream_pass(function(G) return make(G, amount) end, "relief", 10)
