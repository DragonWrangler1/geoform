-- geoform_lakeshores: irregular lake shores, with bays, points and small
-- islands instead of the plain contour of the ground at the lake's level
-- (shores.lua). Applied per column, in the server's copy of the grid and
-- in each mapgen thread's.

local modpath = core.get_modpath("geoform_lakeshores")
geoform.register_stream_pass(dofile(modpath .. "/shores.lua"), "shores")
core.ipc_set("geoform_lakeshores:modpath", modpath)
core.register_mapgen_script(modpath .. "/mapgen.lua")
