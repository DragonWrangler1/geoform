-- geoform_autumn: broadleaf trees in cool country turn, one colour per
-- tree, more of them the colder it is. Needs Geoform's biome palette (for
-- the column heat the mapgen works out); without it this mod does nothing.

local modpath = core.get_modpath("geoform_autumn")

-- Leaf colours per base leaf: name, then the [hsl hue, saturation and
-- lightness shift. Aspen and birch turn gold, the apple trees orange and
-- red. The nodes keep the names geoform gave them, so worlds made before
-- this mod existed load unchanged.
local AUTUMN = {
	["default:leaves"] = {{"orange", -76, 70, 12}, {"red", -98, 80, 8}, {"amber", -64, 60, 14}},
	["default:aspen_leaves"] = {{"gold", -40, 25, 8}, {"amber", -54, 30, 4}},
}
local AUTUMN_TRUNKS = {["default:leaves"] = "default:tree",
	["default:aspen_leaves"] = "default:aspen_tree"}

local function register_leaves()
	local out = {}
	for base, colours in pairs(AUTUMN) do
		local def = core.registered_nodes[base]
		if def then
			local list, short = {}, base:match(":(.+)$")
			for _, c in ipairs(colours) do
				local name = "geoform:" .. short .. "_" .. c[1]
				local mod = ("^[hsl:%d:%d:%d"):format(c[2], c[3], c[4])
				local nd = table.copy(def)
				nd.tiles, nd.special_tiles = {}, nil
				for i, t in ipairs(def.tiles) do
					nd.tiles[i] = type(t) == "string" and t .. mod or t
				end
				if def.special_tiles then
					nd.special_tiles = {}
					for i, t in ipairs(def.special_tiles) do
						nd.special_tiles[i] = type(t) == "string" and t .. mod or t
					end
				end
				nd.groups = table.copy(def.groups or {})
				nd.groups.not_in_creative_inventory = 1
				nd.drop = def.drop or base
				nd.name, nd.mod_origin, nd.type = nil, nil, nil
				core.register_node(":" .. name, nd)
				list[#list + 1] = name
			end
			if core.global_exists("default") and default.register_leafdecay then
				default.register_leafdecay({trunks = {AUTUMN_TRUNKS[base]}, leaves = list, radius = 3})
			end
			out[base] = list
		end
	end
	return out
end

-- Runs after geoform's own on_mods_loaded (this mod depends on it), so the
-- palette's decorations are final. Each tree schematic with leaves that
-- turn is registered again once per colour (in Geoform's fixed variants);
-- the mapgen script picks one.
-- Aspens grow in clones, many trunks from one root, and a clone turns
-- together and to one colour. Their decorations (the palette's aspen
-- schematics) are listed with the number of colours, so the mapgen can
-- pick a colour per clone and a shape per tree.
core.register_on_mods_loaded(function()
	local autumn, clonal = {}, {}
	if geoform.palette_applied then
		local variants = register_leaves()
		for key, def in pairs(core.registered_decorations) do
			local t = geoform.schematic_table(def)
			if t then
				local base
				for _, n in ipairs(t.data) do
					if variants[n.name] then base = n.name break end
				end
				if base then
					local list = {}
					for _, variant in ipairs(variants[base]) do
						local rep = table.copy(def.replacements or {})
						rep[base] = variant
						-- the same fixed variants as the original (seeded)
						for _, h in ipairs(geoform.schematic_variants(t, rep, key)) do
							list[#list + 1] = h
						end
					end
					autumn[tostring(key)] = list
					if type(def.schematic) == "string" and def.schematic:find("[/\\]aspen_[^/\\]*$") then
						clonal[tostring(key)] = #variants[base]
					end
				end
			end
		end
	end
	core.ipc_set("geoform_autumn:schematics", autumn)
	core.ipc_set("geoform_autumn:clonal", clonal)
end)

core.register_mapgen_script(modpath .. "/mapgen.lua")
