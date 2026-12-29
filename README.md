# Geoform

A map generator that extends the idea of **mapgen_rivers** (Gaël de Sailly):
the whole world is pregenerated on a coarse grid and shaped by simulated
geological processes before any chunk is generated. mapgen_rivers has
uplift, river erosion, hillslope diffusion and isostasy. Geoform adds a
**plate tectonics** model that decides *where* and *when* the land rises,
a climate model, and a set of optional terrain features, as a modpack:
the core map generator plus one mod per feature.

![A mountain lake with snowy peaks reflected in the water](screenshots/mountain_lake.jpg)

In-game shots from five worlds with shaders on, most at 18:00.
Seeds 1999 and 1375 are two moments of one plate history; seed 12500
is the next planet (see [plates and their history](#how-a-world-is-made)).

| | |
|---|---|
| ![The evening sun over a mirror-calm lake between two mountains](screenshots/evening_lake.jpg) | ![A frozen lake below a jagged, snow-dusted range](screenshots/snowy_lake.jpg) |
| Seed 1375 | Seed 600, `canyons = 2`, `relief_scale = 0.8` |
| ![A warm bay with savanna, acacias and cacti on red cliffs](screenshots/warm_bay.jpg) | ![A forested coast range on another planet](screenshots/coast_range.jpg) |
| Seed 7300, `heat_mean = 65` | Seed 12500 (planet 1) |
| ![Pine forest climbing towards a snowy ridge](screenshots/forest_peak.jpg) | ![A jagged ridge streaked with streams](screenshots/jagged_ridge.jpg) |
| Seed 1375 | Seed 600, `canyons = 2`, `relief_scale = 0.8` |
| ![A wall of snowy mountains cut by streams](screenshots/snowy_range.jpg) | ![A still sea with low islands on the horizon](screenshots/still_sea.jpg) |
| Seed 1999 | Seed 7300, `heat_mean = 65` |
| ![The frozen lake at 19:00, the last light on the peaks](screenshots/dusk_lake.jpg) | ![The same lake at midnight under the Milky Way](screenshots/night_lake.jpg) |
| Seed 600 at 19:00 | Seed 600 at midnight, clear sky |

![A waterfall at the head of the gorge it has cut back into the rock](screenshots/waterfall_gorge.jpg)

A waterfall at the head of its gorge (seed 1999).

The preview tool draws a whole world before you play it. Seed 1999 with
default settings: relief, yearly rain (westerly winds, rain shadows
behind the ranges) and climate.

![Relief map of a whole world](screenshots/map_relief.jpg)

| Rain | Climate |
|---|---|
| ![Rain map](screenshots/map_rain.jpg) | ![Climate map](screenshots/map_climate.jpg) |

The other four worlds, from top left: seed 1375, seed 12500 (planet 1),
seed 600 with deep canyons and steeper relief, and seed 7300 with a
warmer climate.

![Relief maps of four more worlds](screenshots/map_worlds.jpg)

## Installation

Put this folder in your `mods` directory as `geoform`. For a **new**
world, enable the modpack (`geoform` alone works too, with simpler
terrain) and choose the `singlenode` mapgen (Geoform switches to it if needed).
The first start pregenerates the world grid for the full ±30,000-node
world. The default grid (1031×1031 cells of 60 nodes) takes about a
quarter of the one to two minutes and 9 GB of memory that the finer
2062×2062 grid of 30-node cells needs (see Performance).
It works with Minetest Game and other games that register biomes; no
mods outside the pack are required.

Geoform is a modpack. The `geoform` mod is the map generator itself: it
erodes a starting landscape into the world grid and builds the map from
it. `geoform_plates` provides that starting landscape (plate tectonics).
Without it, new worlds get simple noise continents instead: mountain
ranges, hill country and plains, eroded the same way, but no plates,
plate history or volcanoes (so no plates overlay, cycle phase, rifts,
volcanic ground or earthquakes). Existing worlds keep their grid either way. The other mods in the pack are optional features, each
enabled or disabled per world like any mod:

| Mod | Feature | Needs |
|---|---|---|
| `geoform_plates` | plate tectonics: drifting continents, ranges at plate boundaries, volcanoes (grid; without it, noise continents) | |
| `geoform_climate` | climate from geography: winds, rain shadows, heat; drives river sizes and biomes (grid feature) | |
| `geoform_palette` | Geoform's own biomes, trees and climate-coloured grass (Minetest Game) | |
| `geoform_autumn` | autumn colours on broadleaf trees in cool country | `geoform_palette` |
| `geoform_snow` | snow by climate: patchy when cool, complete when cold | `geoform_palette` |
| `geoform_glaciers` | glacial valleys, fjords and moraines with erratic boulders (grid feature) | `geoform_climate` |
| `geoform_wetlands` | river deltas (grid feature), and marshes with pools, oxbow lakes, reeds and lilies | |
| `geoform_meanders` | lowland rivers that meander across their floodplains, with oxbow lakes (grid feature) | |
| `geoform_atolls` | atolls on sunken volcanoes in warm seas (grid feature), with coral | `geoform_climate` |
| `geoform_lava` | lava creeks on some active volcanoes | |
| `geoform_crags` | jagged crags on young, glacier-carved ranges (crag map: grid feature) | |
| `geoform_geology` | bedrock layers and ore veins that follow the plate history (rock provinces: grid feature) | |
| `geoform_mesas` | mesas and buttes with banded cliffs in hot deserts | `geoform_climate` |
| `geoform_lakeshores` | irregular lake shores with bays, points and islands | |
| `geoform_waterfalls` | spray and a roar at the foot of waterfalls | |
| `geoform_clouds` | a cloud base that suits the world's relief | |
| `geoform_quakes` | earthquakes on seismic ground, and the springs they open | |
| `geoform_worldmap` | the World Map item | |

Feature mods that only decorate the map can be enabled or disabled at any
time; chunks generated before keep how they were made. Grid features
shape the world grid, which is built once when a world is first started:
they take effect in new worlds only. The grid records which ones built
it, and Geoform logs a warning when the enabled ones no longer match. A
grid feature can also be left out of one world with `<name> = false` in
its `geoform.conf` (for example `glaciers = false`).

Writing a feature mod: depend on `geoform` and register a mapgen script
(`core.register_mapgen_script`). It is loaded after Geoform's own, and
finds the hooks in `geoform.mapgen`:
- `geoform.mapgen.rnd(a, b, k)`: a hash, 0..1, the same in every chunk.
- `geoform.mapgen.register_tree_hook(fn)`: `fn(key, heat, x, z)` is asked
  for each tree a decoration places (with `geoform_palette`) and may
  return a schematic handle to place instead.
- `geoform.mapgen.register_column_pass(fn)`: `fn(ctx)` runs whenever the
  mapgen works out a column of chunks' ground heights, before the terrain
  fill, and may lower or raise heights and water levels (marsh pools).
- `geoform.mapgen.register_feature_pass(fn, order)`: `fn(ctx)` runs for
  every chunk right after the decorations, in `order` (coral, boulders,
  reeds).
- `geoform.mapgen.register_surface_pass(fn)`: `fn(ctx)` runs for each
  chunk reaching the surface, after the ore veins and before the grass
  is coloured, with the chunk's node data, bounds and per-column ground
  height, water level and heat.
- `geoform.mapgen.register_stream_pass(make, stage, order)`: `make(G)`
  returns `fn(ctx)`, run inside the world grid's column generation at a
  stage: `base` (the columns as first interpolated: mesas), `shores`
  (lake shores), `streams` (the default: lava creeks) or `relief` (crags,
  then mesas); `order` sorts the passes of a stage. Register the same `make`
  in the main environment with `geoform.register_stream_pass(make,
  stage, order)`, so the server's copy of the grid agrees.
  `G.cell_map(name, bytes, signed)` reads a map that a pregeneration
  step added to the grid.
- `geoform.mapgen.register_bedrock(make)`: bedrock layers and ore veins
  (geology); see `geoform/mapgen.lua` for what `make` returns.
- `geoform.mapgen.grid` is the world grid (`geoform/grid.lua`) and
  `geoform.mapgen.resolve(name)` a node's content id.

What each `ctx` holds is in the comments in `geoform/mapgen.lua` and
`geoform/grid.lua`.

In the main environment (all described in `geoform/init.lua`):
- `geoform.register_pregen_step(name, stage, fn, order)` adds a grid
  feature at a stage of pregeneration (`landscape`, `maps`, `climate`).
- `geoform.register_terrain_source(source)` provides the starting
  landscape (`geoform_plates`; without one, `geoform/fallback_terrain.lua`),
  and `geoform.register_climate_model(model)`
  the climate (`geoform_climate`); one of each.
- `geoform.world_setting(name, default)` reads a setting that is kept
  fixed per world.
- `geoform.schematic_table(def)` and `geoform.schematic_variants(t,
  replacements, key)` register copies of a decoration's schematic in the
  same fixed variants Geoform uses.
- `geoform.register_biome_set(fn)` runs `fn` once all mods are loaded,
  before Geoform's biome control reads the biomes (how `geoform_palette`
  replaces them); `geoform.palette_applied` is true once the palette has
  replaced the game's biomes (a mod that depends on `geoform_palette` can
  check it in its own `on_mods_loaded`).
- `geoform.plate_phase()` (with `geoform_plates`): where the world is in
  the plate cycle, as a description and the fraction of the cycle gone.

## How a world is made

1. **Plates and their history** (`geoform_plates`). The seed is the
   plate time, not a random key, and the plates never stop moving:
   - Seed 0 is one supercontinent with no plates inside it. It rifts at
     once into two to four pieces, and from then on the history is
     simulated (`geoform_plates/history.lua`), 20 seeds per step.
   - **The plate cycle** (`cycle_length`, 2000 seeds): from 0 to 1000 the
     continents spread out, away from each other and towards the poles,
     and the big ones rift again into subcontinents, some of which
     already run into others. At 1000 they are furthest apart. From 1000
     to 2000 the oceans close: every continent turns towards a common
     meeting point, they collide, and by 2000 the land has welded into a
     new supercontinent, which rifts again to start the next cycle.
     The ranges raised where they collide keep rising for as long as the
     continents press together, so they are greatest around the end of
     the cycle (peaks around 750 to 850) without sagging when the continents
     weld, and wear down into old belts
     through the next one.
     (`cycle_length = 0` gives the free-running history below instead.)
   - Every continent moves on its own, keeping its momentum along a
     slowly curving path, and the map edge turns them back (it stands in
     for the far side of the globe). Without the cycle nothing pulls
     continents together: they meet because they move.
   - Continents that meet collide. They press into each other for a
     while, raising a great range along the suture, then move on as one.
     Sutures stay young mountains for a while, then wear down into old
     belts, and after a few cycles they are gone.
   - Without the cycle, a continent that has gathered most of the land
     (a supercontinent), or any big one left alone long enough, rifts
     again along new lines.
     Its pieces are pushed apart from the rift and drift off, and new
     ocean floor opens between them. So the world keeps changing:
     sometimes one supercontinent, sometimes scattered continents in
     the middle of a collision.
   - After each rift the coasts are slowly reshaped and the inland
     landforms reworked (new basins, plains and hill country), so the
     same shapes do not come back cycle after cycle. The total area of
     continent stays about the same.
   - Seas trapped between colliding continents close off. Their floor
     stays low, a basin that may lie below sea level. In wet country it
     fills with a big lake; in dry country it holds a salt lake or dries
     out (`basins`).
   - Neighbouring seeds are nearly the same world. Every 12000 seeds is
     a new planet: seeds 0 to 11999 are planet 0 at different times,
     seed 12000 starts planet 1 with its own supercontinent, climate,
     rivers, caves and crags, 24000 planet 2, and so on for every seed
     Luanti allows (a 20-digit seed is on a planet numbered in the
     trillions). Within a planet the seed is its plate time, 1000 seeds
     per unit: seed 26500 is planet 2 at plate time 2.5. (Worlds made
     before this scheme keep their old one, which folded huge seeds onto
     the first 167 planets; `seed_scheme = 1` in their `geoform.conf`.)
   - `plate_age` sets the time directly (1 = seed 1000).
   - New ocean floor has a mid-ocean ridge down the middle and its oldest,
     deepest floor along the rifted coasts, which are passive margins
     with no mountains.
   - Leading coasts override the old outer ocean, which sinks under
     them: trenches, coastal ranges and volcanic arcs.
   - Landforms move with their continent, so old mountain belts carry
     on across the new oceans, as the Appalachians do in Scotland.
   - Each breakup begins with flood basalts pouring out along the new
     rifts: a lava plateau on both sides that slowly wears down.
   - Volcanoes stay put on their plate as the world ages, and hotspot
     island chains grow longer, their older islands worn and sunk. Some
     active volcanoes run lava down the creeks on their upper flanks,
     with a dry stretch below before the water comes back
     (`geoform_lava`); never where the upper flanks are under snow and
     ice.
   - Other layouts: warped Voronoi plates with 1 to 4 continents placed
     apart (`continent_layout = continents`), or land spread over the map
     (`scattered`).
2. **Boundaries.** Each boundary is classified from the two plates'
   relative velocity:
   | Boundary | Result |
   |---|---|
   | continent–continent collision | wide fold-mountain belt and plateau |
   | ocean under continent | trench, coastal range, volcanic arc |
   | ocean under ocean | trench and volcanic island arc |
   | oceanic divergence | mid-ocean ridge; the sea floor deepens with age |
   | continental divergence | rift valley with raised shoulders |
   | transform | fault valley and pressure ridges |

   Belts vary along their length, with high massifs and lower stretches,
   so the tallest peaks come in groups.
3. **Intraplate ranges.** Some mountains rise far from any boundary, as
   stress is passed inland to fault-block ranges and basement uplifts (like
   the Rockies or Tian Shan). Ancient ranges inside continents rise early
   and are worn down into rounded hills.
4. **Hotspots.** Plates drift over fixed plumes, leaving chains of shield
   volcanoes. The volcanoes get older, smaller and more sunken downstream.
5. **Geological time.** The landscape evolves over several steps:
   - Active boundaries keep rising.
   - Ancient orogens rise early, are abandoned, and wear down into old
     rounded ranges.
   - Each step runs the original terrainlib loop: diffusion, flow routing
     with lakes, stream-power erosion, and isostasy toward the current
     tectonic reference.
   - **Sediment** (`sediment_transport`): the material eroded is carried
     down the rivers and laid down where they can no longer carry it, so
     streams build fans where they leave the mountains, large rivers
     broad, gently sloping valley floors, and rivers fill lakes in from
     their deltas. Most of it still reaches the sea.
6. **Young volcanoes** are added after erosion, so they stay sharp cones,
   and rivers route around them. A cone only rises so far above the
   ground around it: tall volcanoes stand in high country. At node level
   each one gets:
   - irregular radial ravines that end where they meet streams
   - an ash cap near the summit
   - optional lava-flow tongues of dark rock (`geoform_lava_flows`,
     off by default)
   - an irregular crater with a raised rim, holding a lava lake, a crater
     lake or nothing (shield volcanoes get a wide caldera)
7. **Final shaping** (each can be turned off):
   - **Glacial erosion** (`glacial_erosion`): above the snowline,
     glaciers grind summits down faster than rivers can, so peaks stand
     only so far above it. The snowline follows the climate: low towards
     the cold poles, so mountains there are lower, high near the equator.
   - **Landslides** (`landslides`): no slope stays steeper than about 50°
     at grid scale; the excess slides away.
   - **Height limits** (`max_height`, `max_depth` 200): by default there is no
     height limit; erosion keeps the highest peaks at roughly 550 to 800.
     The whole ocean depth is fitted into 200 nodes (`ocean_compress`):
     shallow seas keep their depth, and trenches, ridges and old deep
     floor still show.
   - **Lakes over time** (`lake_sediment`): the river leaving a lake cuts
     its outlet down, more for a bigger river, and the rivers feeding it
     build deltas out from the shallow margins. Small lakes with big
     rivers fill in; large deep basins survive.
   - **Lake size** (`lake_max_area`, 3 km² by default), a backstop after
     that: bigger lakes are
     partly drained by cutting their outlet down, leaving a plain with
     the river running across the old lake bed. Basins too deep for that
     are partly filled with sediment instead.
   - **Estuaries** (`estuaries`): large rivers meet the sea in a widening
     estuary, where the sea floods the low end of the valley.
   - **Rivers at the coast** (`coastal_river_min`): stream systems
     draining less than 0.04 km² don't reach the sea as rivers, so coasts
     get fewer, larger rivers.
8. **Crags** (`geoform_crags`, height set by `crags`), added at map time:
   high ground gets knife-edge ridges about 90 nodes apart and spires
   about 30 apart, up to ~70 nodes tall, from sharpened ridged noise. They
   are tectonic: they form on young ranges that plate boundaries are
   still raising (collisions, coastal ranges, arcs), most strongly near
   and above the snowline where glaciers carve aretes and horns (the crag
   map, made with the grid). Old, worn-down ranges and volcano cones stay
   smooth. Crags fade out towards rivers, dry stream beds and lakes, and
   only ever raise dry ground.
9. **Rendering at map time** uses mapgen_rivers' polygon and river
   algorithm. River width grows with catchment area, lakes sit at their
   real spill levels, and the polygons are twisted to follow the rivers.
   This runs on the emerge threads (`core.register_mapgen_script`), so
   generation is parallel and never blocks the server.

Climate comes from the geography (`geoform_climate`, computed with the
grid, in under 1 s; without it rain is even and biomes follow the game's
heat/humidity noise, and marshes, crags and salt lakes lose their climate
cues):
- **Rain:** moist air comes off the sea with the prevailing wind. It
  blows from the west, towards the east (`westerlies`), and a second,
  weaker flow brings moisture from the equator side and the west: from the south-west north
  of Z 0, from the north-west south of it; towards the poles, more and
  more also from the polar seas (north in the north, south in the south).
  (With `westerlies` off: one wind, random per world or set by
  `geoform_wind_direction`.) Air rising over
  terrain rains heavily, so windward coasts and slopes are wet. Sinking air
  on lee slopes stays dry, so ranges and volcanoes cast rain shadows, and
  land far downwind from the sea is drier.
- **Rivers and erosion:** rainfall weights river flow at every erosion
  step. Wet regions get bigger rivers and more deeply cut valleys, and dry
  regions get fewer and smaller streams.
- **Biomes:** humidity comes from rainfall and heat from latitude plus
  altitude: warm in the middle of the map (the equator), cold towards
  both the north and south edges (the poles). The game's heat/humidity
  noise only adds small local variation, so biomes follow the land, with
  deserts in rain shadows and forests on wet slopes.
- **Coasts:** the sea near land takes the humidity of the nearest land
  (biome climate blends between grid points 30 nodes apart, and a humid
  sea would put a strip of rainforest on every hot coast): a desert
  reaches the water as desert (sand beaches, desert sea floor), and wet
  tropical coasts stay jungle.
- A biome that names no ground nodes is bare stone, as in the engine's own
  mapgens: Minetest Game's coldest heights (`tundra_highland`) are stone
  under snow, with no blob dirt showing through.
  Use `tools/preview.py --view climate` (or `rain`, `heat`) to see it.

Landforms away from plate boundaries:
- **Plains:** stable continental interiors (sedimentary basins) are kept
  flat: little uplift noise and extra smoothing during erosion.
- **Old hill country:** other stable regions carry low, rounded hills in
  bands along an old grain, the stumps of mountain ranges that eroded long
  ago.
- **River channels and meanders** (worlds made since; older worlds keep
  their rivers as they were, `river_style` in `geoform.conf`): a river's
  depth grows with its width, so large rivers are far wider than they
  are deep (about 2 nodes for a stream, 8 for a river 30 wide, 16 for one
  120 wide), with steep banks and a flat bed. On gentle ground, lowland
  rivers swing in meanders across their flat valley floors; in hills and
  mountains they keep to their valleys.
- **Dry washes and slot canyons:** where the climate model makes the land
  dry, small streams carry no water. Their channels still exist, because
  storms cut them. In patches of uplands they are flash-flood slot
  canyons that follow the stream: 2-6 nodes wide and 8-40 deep, often with
  overhanging walls. A stream is only dry if no wet land drains into it:
  water from wetter land upstream keeps flowing all the way down (the
  upstream wetness map, `wetup.bin`, is built on first load). Streams
  entering lakes keep their water near the shore. A slot canyon's
  floor always drains: it comes up to meet the river or lake it joins,
  never cuts below it, and has no closed hollows.
- **Winding slot canyons** (`winding_slots`): slot canyons wander from
  side to side in tight bends, pinch down to a node or two and open into wider chambers. Their walls are
  undercut in a bell shape, narrow at the rim and wider below, fluted
  with thin ledges, and in places the rim leans out over the slot. A
  slot never cuts below the water its wash drains into (found by following
  the grid's rivers downstream to the first wet stream, lake or the sea),
  so near rivers in low country it stays a shallow wash, and it opens out
  to meet the stream it joins. Small potholes are left in the floor. The
  floor is worked out from nearby ground and the world grid only, so a
  slot looks the same whichever chunk it is generated in.

**Lake shores** (`geoform_lakeshores`). Lake shores are warped sideways
and roughened near the waterline, so lakes get bays, points and the odd
island instead of being round. Rivers flowing in are left alone.

**Waterfalls and canyons.**
- A few large upland rivers have cut a canyon back into the land: 20-60
  nodes deep where it starts, getting shallower over a few hundred nodes
  downstream. The river drops into its head in one big waterfall. The
  walls flare out towards the rim and wander, so the canyon is wider at
  the top than at the floor.
- Creeks that reach a canyon cut a narrow side gorge back through its wall
  and fall the full depth at its head.
- Elsewhere, a creek meeting much lower water (a river in a valley, a
  gorge) either cuts a gully down to it in small cascades, or, in about
  45% of areas, cuts a short gorge back into the land with a waterfall at
  its head and a plunge pool below.
- The head of a gorge is cut back into the land: the falls pour from a
  face set back in an open alcove, and the land beside the river above
  the fall keeps its height.

Rivers are at least one node wide and connect edge to edge, so small
streams form an unbroken line of water from source to mouth. Water never
stands higher than the dry ground beside it: each water column's level is
capped at its banks, and streams sit one node below them, so water that
cascades down a step stays in the channel. Water flows after generation,
so steep steps become small cascades. Streams also cut down to the
water they flow into, at most one node per column: a creek meeting a
deeper river cuts a gully through the bank instead of dropping off it.
Overhangs fade out within about 8 nodes of rivers and lakes, so banks
stay where the channel was carved.

Geology reaches the blocks:
- Volcanic provinces use basalt when the game has one (MineClone's basalt,
  Everness volcanic rock, and others).
- Volcano summits are ash (gravel), and lava flows (if enabled) are basalt
  if the game has it, otherwise obsidian.
- Active craters hold lava or water only if the crater can actually hold
  it. For each crater, the mapgen floods the finished crater from the vent
  to find the lowest gap in its rim. The liquid stays one node below that
  gap and fills exactly the basin up to its shoreline. A crater with a
  broken rim stays dry.

Bedrock and ores (`geoform_geology`):
- Pregeneration gives every grid cell a rock province from the plate
  model: sedimentary basin (lowlands, plains and closed basins), young
  mountain belt, old worn-down belt, rift, volcanic province, oceanic
  crust or stable craton. Province edges are wobbled so they don't follow
  the grid.
- Below the soil the rock is layered to suit the province. Basins have
  flat-lying beds with patchy coal seams. Young belts have folded beds
  dipping about 15 degrees. Old belts have steep slabs of deep crust
  (granite and diorite in games that have them). Rifts are tilted fault
  blocks. Rocks that belong to a biome (sandstone, desert stone and
  desert sandstone, silver sandstone) are only bedded under that biome:
  deserts get red sandstone beds, cold deserts (silver sand over stone)
  silver sandstone, and other biomes only rocks of no particular biome,
  so in Minetest Game they keep just their coal seams. Ice sheets and
  other special biome rock are left alone. Stratum ores a game ties to a
  biome but lays in ordinary stone (Minetest Game's cold desert silver
  sandstone) are left out, since a Lua mapgen cannot keep them to their
  biome.
- Ore veins follow the province, on top of the game's own ores: iron,
  copper and tin in young belts; gold, and deeper mese and diamond, in old
  belts, where erosion has brought the deep crust closer to the surface;
  copper and obsidian in rifts; gold, obsidian and mese around volcanoes;
  coal and bog iron in basins. A vein only replaces rock, never soil,
  water or cave air. The game's own scattered ores of those kinds are
  thinned to `scattered_ore_share` (a quarter by default), so a little ore
  is found anywhere but the rich ground is where the veins are.
- Rock hardness (`rock_hardness`, grid): the erosion wears soft ground
  faster than hard. Sedimentary basins and rifts are soft, cratons, old
  mountain belts and lava fields hard, and narrow bands of harder rock run
  through the mountain belts and cratons, where rivers cut gorges and
  fall over them. So basins open into broad lowlands while hard ground
  keeps its relief. 0 turns it off; set before the world is first started.
- Only rocks and ores the game has are used, so it works with Minetest
  Game, Mineclonia and others. It costs no measurable mapgen time.

Glacial valleys (the `geoform_glaciers` mod, a grid feature):
- After the geological evolution, valley glaciers of the last ice age are
  traced: ice builds up above the snowline (20 nodes below today's, as the
  biomes have it), flows down the river network and melts below it.
- Wherever ice flowed, the valley is carved into a U-shaped trough up to
  70 nodes deep and about 200 wide, so mountain valleys have flat floors,
  steep walls and long lakes where the floor was overdeepened. Troughs
  that reach the coast are cut below sea level and flood into fjords.
- A glacier that melted out on land leaves a terminal moraine, a gravel
  ridge bowed across its valley (often damming a lake), strewn with
  erratic boulders of stone and mossy cobble.

Mesas and buttes (`geoform_mesas`):
- Hot deserts (the game's desert stone biome; Minetest Game's `desert`)
  get mesa country: flat-topped mesas up to about 70 nodes tall, lone
  buttes standing in front of them, and broad flats between. Only ground
  well inside the desert's heat and humidity range is used (with the
  altitude chill of the ground before the mesa rose), so other biomes
  are left exactly as they were.
- The rock is in flat, horizontal beds: hard caprock beds of desert stone
  between thicker, softer beds of desert sandstone (with `geoform_geology`). The
  mesa sides climb in ledges that follow the beds: a cliff where a
  caprock bed stands, a steeper slope through the softer rock, and a
  bench on top of each caprock, so the bands show in every cliff and the
  tops are level caprock under a skin of sand.
- Mesas stand back from rivers, washes, lakes and the sea behind a flat
  floor, so the washes run through canyons between them and a desert
  coast has a plain along the shore. A mesa top keeps the
  desert biome of the flats around it. It is worked out per column with
  the rest of the terrain, so it adds no pregeneration time and costs
  nothing outside deserts.

Atolls (`geoform_atolls`):
- An old volcano in a warm sea (`atoll_heat`) whose summit has sunk to
  about sea level becomes an atoll: the reef kept growing at the surface
  while it sank. The summit is replaced by a shallow lagoon, ringed by a
  wandering reef flat awash at sea level with sand islets on it, and the
  reef front drops steeply into deep water outside. The lagoon floor and
  reef front are partly coral blocks and rooted corals.

Meanders (`geoform_meanders`):
- The larger rivers (at least 6 nodes wide) meander where their course
  falls gently, outside canyons and lakes. The meanders are part of the
  erosion: through the later 70% of it, at every step, each such reach
  migrates by a meander migration model (the channel moves sideways at a
  rate set by its curvature there and upstream, so bends grow, sharpen
  and drift downstream, and the banks erode unevenly), going on from
  where it was at the last step. The channel cuts into the valley side
  and planes the ground it sweeps over down to just above the river
  (lateral erosion), so the valley floor widens into a floodplain and
  later bends can grow larger; the ground taken is carried off and laid
  down like the rest of the eroded material. On the finished landscape
  the floodplains are graded to the rivers as they finally are.
- The rivers' final courses are worked out on the finished landscape,
  each going on from its course in the erosion where the river still
  runs there. They stay on their floodplains and keep clear of the other
  rivers; creeks they cross run into them. When the neck of a loop
  closes the river cuts through it, and the loop is left as an oxbow
  lake. The ends of each reach stay where they were, so the river
  network is unchanged around them, and the tributaries that joined the
  old course reach the new one through short channels.
- At map time the channel has the same bed as the other rivers, low
  banks that hold the water, and cut banks where it runs into higher
  ground.
- As the meanders take part in the erosion, enabling the mod changes the
  landscape of a new world (most near the lowland rivers), not only the
  rivers' courses.

Deltas and marshes (`geoform_wetlands`):
- A share of the large rivers that reach the open ocean (`delta_share`,
  half by default; never into lakes or basins below sea level) build a
  delta: a fan of low land, up to about 400 nodes out from the mouth,
  raised over the sea floor where it is less than 30 nodes deep. The
  shelf shapes the delta, and a river with a delta has its estuary filled
  back in. At map time the fan is cut by branching channels at sea level.
- Deltas and glacial valleys are added to the finished landscape, after
  the canyons are placed, and the rivers are re-routed only where they
  changed the ground. So enabling either mod leaves the rest of the world,
  its canyons and their waterfalls included, as it would be without.
- Low flat ground beside large rivers (the floodplain, up to four cells
  out and a few nodes above the river), low coastal flats and deltas
  become marshes in humid climates. Dry country has none, so a desert
  delta is bare land and channels.
- Marshes get shallow pools, one node deep and always held in by the
  ground around them, with water lilies on some and reeds (papyrus or
  sugar cane) along the water.
- Near big rivers the floodplain has oxbow lakes: crescents of water two
  nodes deep, 7 to 13 nodes across, where a meander was cut off.

Overhangs:
- On steep ground the surface is reshaped in 3D: each node checks the
  height of a spot up to 7 nodes to the side, chosen by smooth 3D noise.
  Cliffs therefore lean out, get undercut and grow ledges and rock
  shelters. Gentle ground is unaffected.
- Overhangs follow the same water rules as caves, and leftover single
  blocks are cleaned up.

Caves:
- In the top ~100 nodes there are only small, winding tunnels, about 2–5
  nodes across, some of which open at the surface.
- Large caves start about 20 nodes down and reach full size by 60.
- Caves never meet water. They stay 10 nodes under any river, lake or sea
  bed and 4 nodes below the bed of a wet neighbouring column. Near a river
  bank they also stay up to 12 nodes under the surface.

## Biomes from games and mods

Tested with Minetest Game, Minetest Game with Ethereal, and Mineclonia.
Mineclonia's own singlenode level generator is switched off in Geoform
worlds (Geoform ships the `mcl_levelgen.conf` Mineclonia looks for).
VoxeLibre (MineClone2) registers no biomes or decorations when the mapgen
is singlenode, so under Geoform it only gets the built-in fallback biomes
(grass, sand, snow; no trees).

Games and mods give their biomes height limits made for the engine's own
terrain, which seldom rises above 100 nodes. On Geoform's terrain those
limits would cut a biome off half way up a hill (Ethereal's desert ends at
y 23, its grassland at 71), and whichever biome has the next nearest
climate would take over above it. So Geoform sets the height range of
every biome itself,
the same way for any game:

- Biomes that share a heat/humidity point are one climate with layers
  stacked by height (`grassland`, `grassland_dunes`, `grassland_ocean`).
  The land layer (the one whose name the others extend) reaches up without
  limit: the climate, cooled by altitude, picks the biome at any height.
- Layers above it (`tundra_highland`), and climates that only exist high
  up (Ethereal's `mountain`, Mineclonia's peaks), start at their game
  height times `biome_highland_scale` (default 3), to suit the taller
  relief.
- A land layer the game keeps within 10 nodes of the sea (mangrove, swamp)
  keeps an upper limit, scaled the same way.
- Beach, dune and sea layers keep their limits; gaps between layers are
  closed and the deepest sea layer reaches down without limit.
- Cave biomes (deep with no top node, or below sea level and named for
  caves) are not used for the surface. Biomes far from sea level
  (floatlands, the Nether, the End) are left alone.

Every start writes the result to `geoform_biomes.txt` in the world folder,
and `/geoform_biomes [filter]` shows it in game. To change it, put rules in
`geoform_biomes.conf` in the world folder:

```
# turn a biome off, or back on
mountain = off
grassland_under = on
# set its range (absolute heights) or climate point
desert.y_max = 400
mangrove.y_max = 20
swamp.humidity = 95
```

Fields: `y_min`, `y_max`, `heat`, `humidity`, `weight`, and `above`: the
biome that takes over this biome's climate above its `y_max`
(`grassytwo.y_max = 180` with `grassytwo.above = taiga` turns cold
grassland into taiga on high ground, with taiga's nodes and trees).

`mesa_biome = name` makes a biome the cover of Geoform's mesas instead of
a climate biome: every column a mesa raises takes it, while the desert
floor around keeps its own biome. Its filler becomes the rock of the mesa
walls, laid in beds in step with the mesa's ledges, with the rocks of
the stratum ores the game ties to that biome (Ethereal's brown, grey and
red baked clay) in the soft beds between.

Mods can do the same from Lua before the game starts (add `geoform` to
`optional_depends`; `geoform.mesa_biome = "mesa"` for the mesa biome):

```lua
if core.get_modpath("geoform") then
	geoform.biome_rule("mountain", {off = true})
	geoform.biome_rule("desert", {y_max = 400})
end
```

Geoform also ships rules for some mods in `profiles/<mod>.conf`, used
when that mod is loaded. For Ethereal: its baked clay `mesa` covers the
mesas (its own climate point is cold, which put it on cold mountains);
`fiery` is left out (next to the desert on the climate chart it took a
third of every hot desert, and its lava craters spill down slopes);
`caves` keeps to low ground; the mushroom forest keeps to the wettest
places instead of lining every cool wet coast; and the cold grassland
keeps a thin birch belt and turns to taiga above y 180.
The climate points in the Minetest Game (`default.conf`) and Ethereal
profiles are fitted to real-world climate zones (Whittaker). Heat is read
as temperature (90 = 27 C at the equator, 10 = -20 C at the poles) and
humidity as rainfall (50 = average, +22 per doubling), which sorts every
spot into ice, tundra, taiga, cold or temperate desert, steppe,
shrubland, temperate forest or rainforest, hot desert, savanna, tropical
dry forest or rainforest. On a test planet with all of these, each biome's
point is the centre of its share of the zone it stands for. Ethereal's
fantasy biomes share the zone they look like at a lower weight (a smaller
share). Coniferous forest shares temperate forest and temperate rainforest
with deciduous forest and takes their cool, wet side, so it grows on wet
coasts and on the higher ground of forested hills. On that planet 85%
(Minetest Game) and 89% (Ethereal) of the land
gets a biome of the right zone, against 69% and 64% with the games'
own points.

Profiles come first (the base game's before a mod that re-registers its
biomes), then mod rules, then the world file, which wins.
Rules only change where a biome goes; its nodes, decorations and ores stay
the game's.

Decoration height limits follow the biomes too. A cap at or above the top
of one of the decoration's biomes (Ethereal stops most of its trees and
plants at y 100) goes up with the biome; a floor at or below the bottom of
one goes down with it. Other limits more than 10 nodes above the sea are
scaled by `biome_highland_scale`. Limits near sea level (reeds, kelp,
coral) and far from it (floatlands) are kept.

Decorations that hold a liquid (Ethereal's lava pits and craters, made for
flat lowland) are only placed on flat ground, and a sunken one only where
the ground closes it in on all four sides, so they cannot spill down a
slope.

### Finding a biome

`/geoform_find <biome> [radius] [tp]` finds the nearest spot of a biome
from where you stand and marks it with a waypoint. It picks gentle dry
ground with the biome's own surface over the very edge of the biome
(often a cliff, a river or a moraine), unless none lies within another
400 nodes. `bog` is enough for
`geoform:bog`; a partial name lists the matches, and `/geoform_find` alone
lists every biome the world can have. The radius defaults to 4000 nodes
(at most 30000); `tp` takes you there (needs the `teleport` privilege),
and `/geoform_find stop` ends a search.

It works the biome out the way the map generator does, from the world
grid, without generating anything, so it also finds places nobody has
visited. A quick test on the grid skips the areas where the biome cannot
be; the rest are worked out in full, a little each server step. A biome
close by turns up in a few seconds; a rare one far away can take a
minute or two.

### Biome palette (Minetest Game)

With the `geoform_palette` mod enabled, a Minetest Game world uses geoform's own
biome set instead of the game's: one to three land biomes for each
real-world climate zone, all built from Minetest Game's nodes, trees and
plants.

| Zone | Biome | Ground and plants |
|---|---|---|
| Ice | ice sheet | snow and ice, frozen sea |
| Alpine | alpine rock | bare stone and scree above the treeline, snow-capped |
| Tundra | tundra | permafrost, moss, snow patches, blueberries |
| Polar desert | polar desert | gravel and stony permafrost, snow patches |
| Bog | bog | moss with small pools, stunted spruce and pine scrub, ferns, blueberries |
| Cold steppe | cold steppe | short dry grass, stony ground, snow in hollows |
| Taiga | snowy taiga, boreal forest | snow-laden spruce; spruce, Scots pine and birch on litter, ferns |
| Temperate desert | temperate desert, rock desert | silver sand, dry shrubs; bare sandstone with drifts of sand and gravel |
| Parkland | aspen parkland | grassland with groves of aspen and birch, flowers |
| Aspen forest | aspen forest | dense aspen stands, each one clone, ringed by young suckers, with lupine meadows between them; leaf litter, columbine, aspen boletes and chanterelles in their shade; fireweed, shaggy ink caps and the odd spruce |
| Steppe | dry steppe, prairie | dry grass and bare dirt; tall grass, flowers, old lone apple trees |
| Shrubland | shrubland | bushes, acacia bushes, dry grass |
| Temperate forest and rainforest | deciduous, mixed and coniferous forest, temperate rainforest | apple and aspen; aspen, birch, spruce and Scots pine; spruce and ferns, from warm to cool and wet; dense old-growth spruce, a fern floor, mossy stones and fallen logs |
| Thorn scrub | thorn scrub | bare dry dirt, acacia thickets, small cacti, the odd wide acacia |
| Hot desert | desert, sand desert | desert sand and cacti; sand over sandstone |
| Savanna | savanna | acacia, dry grass, wild cotton |
| Tropical dry forest | tropical dry forest | jungle and acacia trees in grass |
| Rainforest | rainforest | emergent giants over canopy and understory trees, jungle grass |

Each has its shore (gravel, dunes with marram grass, sand, papyrus on dry
dirt, or swamp with papyrus and stilt-rooted trees in the shallows) and sea floor
(frozen, gravel, sand with kelp, or coral in warm seas). The climate points
are the centres of the zones on a test planet, with the newer biomes
placed in the gaps between them so that no biome covers more than about 8%
of a typical world's land. The biomes are named `geoform:<name>`, so the
world's `geoform_biomes.conf` can move them like any other.

The palette also colours Minetest Game's grass by climate, in the way of
the luscious mod. Dirt with grass, both dry grass dirts and the grass and
dry grass plants share greyscale textures and one 256-colour palette
(`geoform_palette/textures/geoform_grass_palette.png`: 32 steps of moisture by 8 of
heat, where moisture is humidity less a share of the heat above 55, as
hot country needs more rain to stay green). The mapgen sets each grass
node's param2 from the heat and humidity where it stands, so grass goes
from lush green through gold to pale straw with the climate, and green
and dry grass blend where their biomes meet. With `geoform_autumn`, cool
country turns: the colder it is, the more of the broadleaf trees show
autumn colours, one colour per tree (aspen and birch gold or amber,
apple trees orange, red or amber), from none at heat 62 to all at 42.
Aspens grow in clones, and a clone (about 36 nodes across) turns
together and to one colour; clones differ in when they turn, so they do
it over a wider range, from none at heat 66 to all at 36, leaving green
clones among the gold.
Towards the treeline (heat after the drop with altitude) the full-sized
trees thin out between heat 40 and 30, and low, wind-sheared krummholz
spruce takes over in the band from 24 to 40. With `geoform_snow`, snow
lies by climate rather than by biome: patchy from heat 34 down and
complete below 24, heavier on slopes facing north, covering grass and
turning the soil under it to dirt with snow.

Dry dirt (and everything drawn with
it, such as dry soil) is recoloured from orange tan to a muted loam brown. The rainforest and coniferous
forest floors have bare grassy patches among the litter. Grass is greener for a few
nodes along lakes and rivers (only its colour changes, not the biome).
Hillsides facing the world's prevailing wind (`wind_from` in the grid's
meta.json, saved at pregeneration) are greener and lee slopes drier: the
climate model's rain shadows at the scale of single hills, again in the
colour only.
Grass that spreads or is
placed later takes the colour of the grass next to it.

The palette has its own trees, 86 schematic files in `geoform_palette/schematics/`
(`<species>_<form>_<n>.mts`, made by `trees.lua`; its `export()` writes
them again after a change, and a new file following the naming is used
automatically):

| Species | Forms |
|---|---|
| Jungle | emergent giants on buttress roots with flat crowns on spreading limbs; canopy trees with leaning or kinked trunks; bushy understory trees; swamp trees on arched stilt roots |
| Aspen | tall, with a narrow columnar crown; young |
| Birch | clumps of two or three slender, leaning stems, and single stems, with airy weeping crowns (aspen wood and leaves) |
| Acacia | umbrella trees with flat, layered pads on forking limbs; wide, leaning trees under one broad crown |
| Apple | broad, orchard-like trees with round crowns; taller forest trees; young trees; old, gnarled trees on 2x2 trunks standing alone on the prairie; apples among the outer leaves |
| Pine | spruce, tall cones of drooping tiers; the same with snow on the tiers (snowy taiga); Scots pine, a bare trunk with a flat crown; small young cones; old-growth spruce up to 40 nodes tall on 2x2 trunks, plain and snowy |

Wood runs through every clump of leaves so the leaves do not decay.

A tree is only built in the chunk its base is in, so geoform leaves out
any schematic (of any game or mod) that would stick out of the top of
the generated area instead of cutting its top off. Giants (schematics at
least 32 nodes tall, such as the old-growth spruce) are not left out:
the mapgen reports them, and once the area above has been generated they
are placed whole from the main thread (`giants.lua`). Giants still
waiting are kept in mod storage, so a restart does not lose them.

The palette replaces the game's biomes and the decorations tied to them.
Decorations of other mods stay, and flowers, mushrooms, water lilies,
butterflies, fireflies and wild cotton come back in the palette's biomes
when their mods are loaded. It is not used when a mod adds biomes of its
own (Ethereal), and it only changes chunks generated after it is enabled. It
adds three wildflowers of its own, lupine, fireweed and columbine (nodes
`geoform:lupine`, `geoform:fireweed`, `geoform:columbine`), plain flowers
like the game's: they spread, make violet, magenta and blue dye and go in
flower pots. Three mushrooms join the game's two: aspen boletes, chanterelles
and shaggy ink caps (`geoform:mushroom_bolete`, `geoform:mushroom_chanterelle`,
`geoform:mushroom_shaggy`), all edible. Fallen leaves (`geoform:leaf_litter`)
lie in a ring around the foot of every aspen, in the colour of its own
crown (green, gold or amber, from a 16-colour palette), thick near the
trunk and browning and thinning towards the edge; where rings meet, the
nearest tree's colour wins.

## Waterfall mist and sound

Wherever the mapgen makes water fall four nodes or more (waterfalls at
the heads of gorges and canyons, cascades, rivers dropping off coastal
cliffs), it reports the foot of the fall to the server. Players near it
see spray drifting up from the plunge pool and hear a looping roar, both
growing with the height of the fall. Up to six falls within 48 nodes are
active per player. The roar (`geoform_waterfalls/sounds/geoform_waterfall.ogg`)
is generated noise. This is the
`geoform_waterfalls` mod; falls are only reported in chunks generated while
it is enabled.

## Clouds

The cloud base is set a third of the way up the world's tallest summit
(about 2.5 km if the summits stand for the Himalaya; never below the
engine's 120), so hills and most ranges stay below the clouds and the
high peaks rise through them. `cloud_height` sets it by hand. This is the
`geoform_clouds` mod; disable it to leave the clouds to the engine and
other mods.

## Earthquakes and springs

On seismic ground (young mountain belts, rifts and volcanic provinces,
the more so the more active the belt) the ground now and then trembles
for a few seconds: the view shakes, dust puffs up and a low rumble rolls
past. On the most active ground that happens about every half hour of
play (`quake_interval`). Nothing is moved or broken, but a stronger quake
sometimes opens a small spring on a hillside nearby: a river water source
that trickles downhill (`quake_springs`; never in protected areas).
Players with the `server` privilege can start one with `/quake`. This is
the `geoform_quakes` mod.

## World Map

The **World Map** item (`geoform:world_map`, from the `geoform_worldmap`
mod) shows the whole world as
the grid draws it: relief shading, seas by depth, lakes, rivers and land
coloured by climate, with snow on the high peaks. A red marker shows
where you are; **+** and **-** zoom in and out (up to 64 times, around
the picked point), **Centre on me** zooms to where you are. Places you
have not been yet stay under parchment: the map remembers every part of
the world you have walked within about half a kilometre of, separately
for each player. Players with the `server` privilege see the whole map
without fog.

Click the map to pick a point (or type its X and Z); zoomed in all the
way, a click is as precise as the world grid (about 30 nodes). **Add
waypoint** keeps it, with a name: waypoints are marked on the map and
shown in the world as markers with their distance, up to 30 per player.
Selecting a waypoint in the list picks it again. Players with the
`teleport` privilege get **Teleport there**, which sets them on the
ground at the picked point.

**Plates** shows the tectonic plates over the map: their boundaries,
red where the plates on either side converge (mountain belts, trenches
and arcs), yellow where they pull apart (ridges and rifts) and white
where they slide past each other, and an arrow on each plate for the way
it moves. Below the waypoints the map names the world's planet and plate
time, and where the world is in the plate cycle (a supercontinent
rifting, continents drifting apart, at their furthest apart, oceans
closing, or a new supercontinent forming).

**History** shows how the landscape formed: the starting landscape, the
map after each erosion step (mountains rising, rivers carving valleys,
lakes filling and draining) and the world as it is now. Drag the slider
to a step, or press **Play** to watch it. It is recorded when the grid
is made (`timelapse.bin`, about 3 MB), so worlds made before it do not
have it.

Players with the `server` privilege also get **Planet seeds**: every seed
of the world's planet, grouped by stage of the plate cycle, with this
world's seed marked, in a box they can select and copy from. Handy for
picking the seed of a new world at a chosen moment of the same planet's
history.

Sneak and place the map on a wall to hang it there: a 2x2 picture of the
map with the parts its owner had explored, refreshed whenever the owner
right-clicks it. Right-clicking a wall map opens the map for anyone.
Digging it gives the World Map back.

Craft it from eight paper around a mese crystal fragment (in other games:
a compass, redstone or an iron ingot, whichever the game has). The image
is drawn once per world (well under a second) and kept in the world's
grid folder.

## Performance

The default map covers the whole Luanti world: a 1031×1031 grid with 60
nodes per cell (61,860 nodes across). A 2062×2062 grid with 30 nodes per
cell is the same world with finer rivers and valleys; its pregeneration
takes one to two minutes and needs up to about 9 GB of memory once, on
the first start, and the default grid about a quarter of that time. The result is
stored in `<world>/geoform/`, and the running server then uses
about 100 MB for it. Worlds made earlier keep their size, because the
settings are frozen in `<world>/geoform.conf`. In Minetest Game, a chunk
with ground takes about 100 ms on one emerge thread, and sky chunks return
at once.

## Preview a world before playing

`tools/preview.py` draws a shaded relief map of the whole world from its
pregenerated grid. The map shows height colours, hillshading, sea depth,
lakes, rivers, active volcanoes and a coordinate grid in nodes, with north
up and a yellow cross at 0,0. It needs Python 3 with numpy and Pillow, plus
zstd: either the `zstandard` module or the `zstd` command.

```
# a world you already have (also works if it was never opened)
python3 tools/preview.py ~/.minetest/worlds/myworld

# try a seed: creates a playable world folder with the grid ready
# (every 12000 seeds is a planet; within it the seed is the plate time:
# 0 = supercontinent, then continents drift, collide and rift again,
# 1000 seeds per time unit)
python3 tools/preview.py --seed 500 --world ~/.minetest/worlds/age500

# quick look: one pixel per cell, no crag detail (same world and grid)
python3 tools/preview.py --seed 500 --world ~/.minetest/worlds/age500 --fast

# extra options: plate boundaries, setting overrides, rebuild the grid
python3 tools/preview.py ~/.minetest/worlds/myworld --plates
python3 tools/preview.py ~/.minetest/worlds/myworld --regen --set geoform_plates=16
```

If the world has no grid yet, the script runs Luanti headless with
`geoform_pregen_only = true`. That builds the grid (one to two minutes
for the whole world), saves it and stops before any map is generated. A
world it creates gets the pack's grid-shaping mods (plates, climate,
glaciers, wetlands, atolls, crags and geology) enabled; enable the rest
before playing. Settings come from your
`minetest.conf` unless you pass `--config`. The image is saved as
`<world>/geoform_preview.png` unless you pass `-o`. Run
`tools/preview.py --help` for all options.

The crags and height limits are added by the mapgen, not stored in the
grid, so the script adds them itself: it reproduces the engine's value
noise, so the same ranges come out jagged, at the same heights. It draws
them at the output resolution (15 nodes per pixel by default), which
makes it a few seconds slower and uses about 1.6 GB of memory for a
full-size world. Pass `--no-crags` to leave them out.

## Settings

Each mod of the pack has its own settings (its `settingtypes.txt`, also
in the game's settings menu): the grid, erosion, rivers and caves in
`geoform`; plates, continents, hotspots, plains and hill country in
`geoform_plates`; wind and heat in `geoform_climate`; and so on. A few to
start with:
- `geoform_relief_scale` (default 0.5) sets mountain height.
- `geoform_wind_direction` (`geoform_climate`) is the compass direction
  the wind comes from (270 = from the west, -1 = random), in worlds
  without `geoform_westerlies`. `geoform_heat_mean` and
  `geoform_heat_gradient` set the average biome heat and how much colder
  the poles are than the equator.
- `geoform_lake_evaporation` sets how fast lakes evaporate: higher means
  more lakes in dry country shrink to salt lakes or dry out.

Settings that shape the world grid are frozen per world in
`<world>/geoform.conf` on its first start. Delete `<world>/geoform/` and
the generated map to regenerate.

## Authors and license

Geoform: DragonWrangler1. Plate history, tectonics, climate, water
balance, terrain features, chunk generator, feature mods and preview
tool, and the changes to the files taken from mapgen_rivers.

Based on mapgen_rivers by Gaël de Sailly. `geoform/terrainlib_lua/`
(river erosion, flow routing; with modifications) and
`geoform/geometry.lua` come from mapgen_rivers, and the grid renderer in
`geoform/grid.lua` is adapted from its
`polygons.lua` and `heightmap.lua`. Flow routing algorithm: Cordonnier,
G., Bovy, B., & Braun, J. (2019), Earth Surface Dynamics, 7(2), 549-562.

License: code LGPLv3 (see LICENSE), like mapgen_rivers. Media
(textures, sounds, schematics) CC BY-SA 3.0; LICENSE-media.txt lists each
file's author. The grass and dry dirt textures are derived from Minetest
Game's, by TumeniNodes, paramat and BlockMen.
