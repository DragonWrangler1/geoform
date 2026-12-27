-- geoform_lava: lava creeks on some active volcanoes (lava.lua). Applied
-- to the server's copy of the world grid and, through the mapgen script,
-- to each mapgen thread's.

local modpath = core.get_modpath("geoform_lava")
geoform.register_stream_pass(dofile(modpath .. "/lava.lua"))
core.ipc_set("geoform_lava:modpath", modpath)
core.register_mapgen_script(modpath .. "/mapgen.lua")
