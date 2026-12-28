-- geoform_meanders: lowland rivers that meander. During the erosion at
-- pregeneration the gently falling reaches of the larger rivers migrate
-- and plane their floodplains, and on the finished landscape their
-- courses are saved (reaches.lua, migrate.lua); the mapgen draws their
-- channels and oxbow lakes along those lines (channels.lua), in the
-- server's copy of the grid and in each mapgen thread's.

local modpath = core.get_modpath("geoform_meanders")
geoform.register_grid_map("meander")
geoform.register_grid_map("meanders")
local reaches = dofile(modpath .. "/reaches.lua")
-- (one name: geoform.conf's meanders = false turns both off)
geoform.register_pregen_step("meanders", "erosion", reaches.erosion)
-- (after the other landscape steps: glaciers, deltas)
geoform.register_pregen_step("meanders", "landscape", reaches.landscape, 10)
geoform.register_pregen_step("meanders", "maps", reaches.maps)
geoform.register_stream_pass(dofile(modpath .. "/channels.lua"), "base", -10)
core.ipc_set("geoform_meanders:modpath", modpath)
core.register_mapgen_script(modpath .. "/mapgen.lua")
