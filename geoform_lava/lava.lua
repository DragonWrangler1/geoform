-- geoform_lava/lava.lua: lava creeks. On some active volcanoes the creeks
-- on the upper flanks run with lava instead of water (not where the upper
-- flanks are under snow and ice, nor near lakes or the sea). Returns
-- make(G), which builds the stream pass for one copy of the world grid.

local floor, max, min = math.floor, math.max, math.min

return function(G)
	local blocksize = G.blocksize

	-- Lava creeks: on some volcanoes the creeks on the upper flanks run with
	-- lava instead of water. Where a lava creek ends, the cooled lava has
	-- built a dam (the flow's toe) higher than the lava, so it pools there and
	-- does not run on down the bed (flowing liquid that falls renews itself);
	-- below that the bed is dry for a stretch (LC_GAP nodes) and then the
	-- water comes back, so lava never meets water. Not inside the crater,
	-- which has its own liquid.
	local LC_GAP = 24
	local LCG = {} -- (columns of the dry stretch)
	local function lava_creeks(v, wet, x0, z0, nx, nz, H, WS, LAVA)
		if v.lake_level then return end -- (a crater lake would meet the lava)
		-- (and none near lakes or the sea: wet)
		local R = v.R
		local r1 = R * 0.6
		local rin = v.rc * 1.5
		local keepw2 = (2.5 * blocksize) ^ 2         -- water kept this near
		local keep2 = (2.5 * blocksize + LC_GAP) ^ 2 -- lava only beyond this
		local j, ng = 0, 0
		for z = z0, z0 + nz - 1 do
			local dz = z - v.z
			for x = x0, x0 + nx - 1 do
				j = j + 1
				local dx = x - v.x
				local d2 = dx * dx + dz * dz
				if d2 < (r1 + LC_GAP) ^ 2 and d2 > rin * rin then
					local w = WS[j]
					if w > H[j] then
						-- distance to the nearest lake or sea cell: near it the
						-- water stays; further out a dry stretch; then lava
						local dw = 1e18
						for k = 1, #wet, 2 do
							local ex, ez = x - wet[k], z - wet[k + 1]
							local e2 = ex * ex + ez * ez
							if e2 < dw then dw = e2 end
						end
						if dw >= keepw2 then
							if d2 < r1 * r1 and dw >= keep2 then
								local l = floor(w)
								if not LAVA[j] or LAVA[j] < l then LAVA[j] = l end
							else
								ng = ng + 1; LCG[ng] = j
							end
							WS[j] = -1e9
						end
					end
				end
			end
		end
		-- the dam: dry-stretch columns near the lava rise above it
		for k = 1, ng do
			local c = LCG[k]
			local cx = (c - 1) % nx
			local cz = (c - 1 - cx) / nx
			local top = -1e9
			for oz = max(cz - 2, 0), min(cz + 2, nz - 1) do
				for ox = max(cx - 2, 0), min(cx + 2, nx - 1) do
					local l = LAVA[oz * nx + ox + 1]
					if l and l > top then top = l end
				end
			end
			if top > -1e9 and H[c] < top + 1 then H[c] = top + 1 end
		end
	end

	-- Per volcano: false, or the lakes and sea near its creeks (grid cells,
	-- so every chunk agrees), which the lava keeps well away from.
	local creeks = {}
	local function creek_info(v)
		local c = creeks[v]
		if c ~= nil then return c end
		c = false
		if G.volcano_rand(v, 20) < 0.35 and not G.volcano_icy(v) then
			local X, Z = G.grid_size()
			local wet, nw = {}, 0
			local rr = math.ceil((v.R * 0.6 + 24) / blocksize) + 4
			for cz = max(v.cy - rr, 0), min(v.cy + rr, Z - 1) do
				for cx = max(v.cx - rr, 0), min(v.cx + rr, X - 1) do
					if (cx - v.cx) ^ 2 + (cz - v.cy) ^ 2 <= rr * rr and G.cell_wet(cx, cz) then
						local wx2, wz2 = G.cell_to_world(cx, cz)
						wet[nw + 1], wet[nw + 2] = wx2, wz2
						nw = nw + 2
					end
				end
			end
			c = wet
		end
		creeks[v] = c
		return c
	end

	return function(ctx)
		local vols, x0, z0, x1, z1 = ctx.volcanoes, ctx.x0, ctx.z0, ctx.x1, ctx.z1
		for k = 1, #vols do
			local v = vols[k]
			if v.x + v.R >= x0 and v.x - v.R <= x1 and v.z + v.R >= z0 and v.z - v.R <= z1 then
				local wet = creek_info(v)
				if wet then
					lava_creeks(v, wet, x0, z0, ctx.nx, ctx.nz, ctx.H, ctx.WS, ctx.LAVA)
				end
			end
		end
	end
end
