-- geoform_lava, in the mapgen threads: lava creeks (lava.lua).

geoform.mapgen.register_stream_pass(dofile(core.ipc_get("geoform_lava:modpath") .. "/lava.lua"))
