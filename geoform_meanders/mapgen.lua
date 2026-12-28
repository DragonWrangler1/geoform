-- geoform_meanders, in the mapgen threads: the meandering channels
-- (channels.lua).

local modpath = core.ipc_get("geoform_meanders:modpath")
geoform.mapgen.register_stream_pass(dofile(modpath .. "/channels.lua"), "base", -10)
