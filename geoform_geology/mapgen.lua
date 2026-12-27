-- geoform_geology, in the mapgen threads: bedrock layers and ore veins
-- (geology.lua).

geoform.mapgen.register_bedrock(dofile(core.ipc_get("geoform_geology:modpath") .. "/geology.lua").new)
