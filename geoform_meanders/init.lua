-- geoform_meanders: lowland rivers that meander. At pregeneration the
-- gently falling reaches of the larger rivers are grown into meander
-- belts (reaches.lua, migrate.lua); the mapgen draws their channels and
-- oxbow lakes along those lines (channels.lua), in the server's copy of
-- the grid and in each mapgen thread's.

local modpath = core.get_modpath("geoform_meanders")
geoform.register_grid_map("meander")
geoform.register_grid_map("meanders")
local reaches = dofile(modpath .. "/reaches.lua")
geoform.register_pregen_step("meanders", "maps", function(ctx) reaches(ctx) end)
geoform.register_stream_pass(dofile(modpath .. "/channels.lua"), "base", -10)
core.ipc_set("geoform_meanders:modpath", modpath)
core.register_mapgen_script(modpath .. "/mapgen.lua")
