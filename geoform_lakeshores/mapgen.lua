-- geoform_lakeshores, in the mapgen threads: irregular lake shores (shores.lua).

geoform.mapgen.register_stream_pass(dofile(core.ipc_get("geoform_lakeshores:modpath") .. "/shores.lua"), "shores")
