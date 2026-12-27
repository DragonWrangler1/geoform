-- geoform_snow: snow lies by climate rather than by biome. All the work is
-- done in the mapgen threads; it needs Geoform's biome palette (for the
-- column heat the mapgen works out), and does nothing without it.

core.register_mapgen_script(core.get_modpath("geoform_snow") .. "/mapgen.lua")
