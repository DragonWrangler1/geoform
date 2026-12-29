-- Wildflowers, mushrooms and leaf litter of the aspen forest
-- (geoform_palette). The flowers and mushrooms are plain ones like
-- Minetest Game's (flowers spread, make dye and go in flower pots;
-- mushrooms are food). All are registered whenever the mod is on, palette
-- or not, so that worlds keep them.

local S = core.get_translator and core.get_translator("geoform_palette") or function(s) return s end

local FLOWERS = {
	-- name, description, dye colour, selection box (tall ones reach higher)
	{"lupine", S("Lupine"), "violet", {-0.25, -0.5, -0.25, 0.25, 0.4375, 0.25}},
	{"fireweed", S("Fireweed"), "magenta", {-0.25, -0.5, -0.25, 0.25, 0.5, 0.25}},
	{"columbine", S("Columbine"), "blue", {-0.3125, -0.5, -0.3125, 0.3125, 0.375, 0.3125}},
}

local sounds = core.global_exists("default") and default.node_sound_leaves_defaults
	and default.node_sound_leaves_defaults() or nil

for _, f in ipairs(FLOWERS) do
	local name, tex = "geoform:" .. f[1], "geoform_" .. f[1] .. ".png"
	core.register_node(":" .. name, {
		description = f[2],
		drawtype = "plantlike",
		waving = 1,
		tiles = {tex},
		inventory_image = tex,
		wield_image = tex,
		sunlight_propagates = true,
		paramtype = "light",
		walkable = false,
		buildable_to = true,
		groups = {snappy = 3, flower = 1, flora = 1, attached_node = 1, flammable = 1,
			["color_" .. f[3]] = 1},
		sounds = sounds,
		selection_box = {type = "fixed", fixed = f[4]},
	})
	if core.global_exists("flowerpot") and flowerpot.register_node then
		flowerpot.register_node(name)
	end
end

-- Mushrooms: name, description, food value, selection box
local MUSHROOMS = {
	{"mushroom_bolete", S("Aspen Bolete"), 2, {-0.25, -0.5, -0.25, 0.25, 0.0, 0.25}},
	{"mushroom_chanterelle", S("Chanterelle"), 1, {-0.375, -0.5, -0.375, 0.375, -0.1875, 0.375}},
	{"mushroom_shaggy", S("Shaggy Ink Cap"), 1, {-0.25, -0.5, -0.25, 0.25, 0.125, 0.25}},
}
for _, m in ipairs(MUSHROOMS) do
	local name, tex = "geoform:" .. m[1], "geoform_" .. m[1] .. ".png"
	core.register_node(":" .. name, {
		description = m[2],
		drawtype = "plantlike",
		tiles = {tex},
		inventory_image = tex,
		wield_image = tex,
		paramtype = "light",
		sunlight_propagates = true,
		walkable = false,
		buildable_to = true,
		groups = {mushroom = 1, food_mushroom = 1, snappy = 3, attached_node = 1, flammable = 1},
		sounds = sounds,
		on_use = core.item_eat(m[3]),
		selection_box = {type = "fixed", fixed = m[4]},
	})
	if core.global_exists("flowerpot") and flowerpot.register_node then
		flowerpot.register_node(name)
	end
end

-- Leaf litter: a carpet of fallen leaves, only its top face drawn. The
-- greyscale leaves take one of 16 colours from the palette (param2 // 4:
-- mostly dead brown, then red, orange, yellow and a little green); the
-- low two bits turn it, so the pattern does not repeat. Placed by hand it
-- is dead brown.
local none = "[combine:1x1"
core.register_node(":geoform:leaf_litter", {
	description = S("Leaf Litter"),
	drawtype = "nodebox",
	tiles = {"geoform_leaf_litter.png", none, none, none, none, none},
	inventory_image = "geoform_leaf_litter.png",
	wield_image = "geoform_leaf_litter.png",
	use_texture_alpha = "clip",
	paramtype = "light",
	paramtype2 = "color4dir",
	palette = "geoform_leaf_litter_palette.png",
	color = "#926c46",
	sunlight_propagates = true,
	walkable = false,
	buildable_to = true,
	floodable = true,
	node_box = {type = "fixed", fixed = {-0.5, -0.5, -0.5, 0.5, -0.484375, 0.5}},
	selection_box = {type = "fixed", fixed = {-0.5, -0.5, -0.5, 0.5, -0.4375, 0.5}},
	groups = {snappy = 3, attached_node = 1, flammable = 2, leaf_litter = 1},
	sounds = sounds,
})
