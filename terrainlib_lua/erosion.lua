-- erosion.lua
-- From mapgen_rivers by Gaël de Sailly (LGPLv3); modified for geoform by DragonWrangler1.

-- This is the main file of terrainlib_lua. It registers the EvolutionModel object and some of the 

local function erode(model, time)
	-- Apply river erosion on the model
	-- Erosion model is based on the simplified version of the stream-power law Ey = K×A^m×S
	-- where Ey is the vertical erosion speed, A catchment area of the river, S slope along the river, m and K local constants.
	-- It is equivalent to considering a horizontal erosion wave travelling at Ex = K×A^m, and this latter approach allows much greather time steps so it is used here.
	-- For each point, instead of moving upstream and see what point the erosion wave would reach, we move downstream and see from which point the erosion wave would reach the given point, then we can set the elevation.
	local mmin, mmax = math.min, math.max
	local dem = model.dem
	local dirs = model.dirs
	local lakes = model.lakes
	local rivers = model.rivers
	local sea_level = model.params.sea_level
	local K = model.params.K
	local m = model.params.m
	local X, Y = dem.X, dem.Y
	local scalars = type(K) == "number" and type(m) == "number"

	local erosion_time
	if model.params.variable_erosion then
		erosion_time = {}
	else
		erosion_time = model.erosion_time or {}
		model.erosion_time = erosion_time -- (reused next time)
	end

	if scalars then
		for i=1, X*Y do
			local etime = 1 / (K*rivers[i]^m) -- Inverse of erosion speed (Ex); time needed for the erosion wave to move through the river section.
			erosion_time[i] = etime
			lakes[i] = mmax(lakes[i], dem[i], sea_level) -- Use lake/sea surface if higher than ground level, because rivers can not erode below.
		end
	else
		for i=1, X*Y do
			local etime = 1 / (K[i]*rivers[i]^m[i])
			erosion_time[i] = etime
			lakes[i] = mmax(lakes[i], dem[i], sea_level)
		end
	end

	for i=1, X*Y do
		local iw = i
		local remaining = time
		local new_elev
		while true do
			-- Explore downstream until we find the point 'iw' from which the erosion wave will reach 'i'
			local inext = iw
			local d = dirs[iw]

			-- Follow the river downstream (move 'iw')
			if d == 0 then -- If no flow direction, we reach the border of the map: set elevation to the latest node's elev and abort.
				new_elev = lakes[iw]
				break
			elseif d == 1 then
				inext = iw+X
			elseif d == 2 then
				inext = iw+1
			elseif d == 3 then
				inext = iw-X
			elseif d == 4 then
				inext = iw-1
			end

			local etime = erosion_time[iw]
			if remaining <= etime then -- We have found the node from which the erosion wave will take 'time' to arrive to 'i'.
				local c = remaining / etime
				new_elev = (1-c) * lakes[iw] + c * lakes[inext] -- Interpolate linearly between the two nodes
				break
			end

			remaining = remaining - etime -- If we still don't reach the target time, decrement time and move to next point.
			iw = inext
		end

		dem[i] = mmin(dem[i], new_elev)
	end
end

local function diffuse(model, time)
	-- Apply diffusion using finite differences methods
	-- Adapted for small radiuses
	local mmax = math.max
	local dem = model.dem
	local X, Y = dem.X, dem.Y
	local d = model.params.d
	-- 'd' is equal to 4 times the diffusion coefficient
	local dmax = d
	if type(d) == "table" then
		dmax = -math.huge
		for i=1, X*Y do
			dmax = mmax(dmax, d[i])
		end
	end

	local diff = dmax * time
	-- diff should never exceed 1 per iteration.
	-- If needed, we will divide the process in enough iterations so that 'ddiff' is below 1.
	local niter = math.floor(diff) + 1
	local ddiff = diff / niter

	local temp = model.diffuse_temp or {}
	model.diffuse_temp = temp
	for n=1, niter do
		local i = 1
		for y=1, Y do
			local iN = (y==1) and 0 or -X
			local iS = (y==Y) and 0 or X
			for x=1, X do
				local iW = (x==1) and 0 or -1
				local iE = (x==X) and 0 or 1
				-- Laplacian Δdem × 1/4
				temp[i] = (dem[i+iN]+dem[i+iE]+dem[i+iS]+dem[i+iW])*0.25 - dem[i]
				i = i + 1
			end
		end

		for i=1, X*Y do
			dem[i] = dem[i] + temp[i]*ddiff
		end
	end
end

-- Directory of this file, set by the caller (geoform sets
-- TERRAINLIB_PATH before loading; falls back to the mod path).
local modpath = rawget(_G, "TERRAINLIB_PATH") or
	(core.get_modpath(core.get_current_modname()) .. "/terrainlib_lua/")

local rivermapper = dofile(modpath .. "rivermapper.lua")
local gaussian = dofile(modpath .. "gaussian.lua")

local function flow(model)
	model.dirs, model.lakes = rivermapper.flow_routing(model.dem, model.dirs, model.lakes, 'semirandom',
		model.params.ocean_outlet and model.params.sea_level or nil)
	model.rivers = rivermapper.accumulate(model.dirs, model.rivers, model.rain)
end

-- Re-routes after a local change of the terrain: rivers keep their
-- courses wherever the ground still leads them, and no random numbers are
-- drawn (see method 'keep' in rivermapper.lua).
local function reflow(model)
	model.dirs, model.lakes = rivermapper.flow_routing(model.dem, model.dirs, model.lakes, 'keep',
		model.params.ocean_outlet and model.params.sea_level or nil)
	model.rivers = rivermapper.accumulate(model.dirs, model.rivers, model.rain)
end

local function uplift(model, time)
	-- Raises the terrain according to uplift rate (model.params.uplift)
	local dem = model.dem
	local X, Y = dem.X, dem.Y
	local uplift_rate = model.params.uplift
	if type(uplift_rate) == "number" then
		local uplift_total = uplift_rate * time
		for i=1, X*Y do
			dem[i] = dem[i] + uplift_total
		end
	else
		for i=1, X*Y do
			dem[i] = dem[i] + uplift_rate[i]*time
		end
	end
end

local function noise(model, time)
	-- Adds noise to the terrain according to noise depth (model.params.noise)
	local random = math.random
	local dem = model.dem
	local noise_depth = model.params.noise * 2 * time
	local X, Y = dem.X, dem.Y
	for i=1, X*Y do
		dem[i] = dem[i] + (random()-0.5) * noise_depth
	end
end

-- Isostasy
-- The geological process where the lithosphere floats on underlying layers,
-- causing vertical adjustments in terrain elevation to maintain equilibrium.
-- Here, we simulate isostasy as a tendency for the terrain to move toward a
-- reference elevation, using a large-radius Gaussian blur to approximate lithosphere
-- rigidity at large scales.

-- Define or update the isostasy reference elevation
local function define_isostasy(model, ref, link)
    -- If no reference provided, use the current DEM as baseline
    ref = ref or model.dem
    if link then
        -- Link the isostasy reference directly (changes to ref affect model.isostasy_ref)
        model.isostasy_ref = ref
        return
    end

    local X, Y = ref.X, ref.Y
    local ref2 = model.isostasy_ref

    -- Create or resize the isostasy reference buffer
    if not ref2 or ref2.X ~= X or ref2.Y ~= Y then
        ref2 = {X = X, Y = Y}
        model.isostasy_ref = ref2
    end

    -- Copy values from ref into isostasy_ref buffer
    for i = 1, X * Y do
        ref2[i] = ref[i]
    end

    return ref2
end

-- Apply isostatic compensation on the model's terrain
local function isostasy(model)
    local dem = model.dem
    local ref = model.isostasy_ref

    if not ref then
        -- No reference defined; nothing to do
        return
    end

    local X, Y = dem.X, dem.Y

    -- Temporary buffer for elevation differences
    local diff = model.isostasy_diff
    if not diff or diff.X ~= X or diff.Y ~= Y then
        diff = {X = X, Y = Y}
        model.isostasy_diff = diff
        model.isostasy_tmp = {}
    end

    -- Calculate difference between reference equilibrium and current elevation
    for i = 1, X * Y do
        diff[i] = ref[i] - dem[i]
    end

    -- Blur the difference map with Gaussian blur to simulate large-scale lithosphere compensation
    if model.params.coarse_isostasy then
        -- (geoform) on a grid 4 times coarser, then interpolated
        -- back: the blur is ~50 cells wide, so nothing is lost but time
        local F = 4
        local Xc, Yc = math.ceil(X / F), math.ceil(Y / F)
        local c = model.isostasy_coarse
        if not c or c.X ~= Xc or c.Y ~= Yc then
            c = {X = Xc, Y = Yc}
            model.isostasy_coarse = c
            model.isostasy_ctmp = {}
            model.isostasy_cnt = {}
        end
        local cnt = model.isostasy_cnt
        for k = 1, Xc * Yc do c[k] = 0; cnt[k] = 0 end
        for y = 0, Y - 1 do
            local cr = math.floor(y / F) * Xc + 1
            local r = y * X + 1
            for x = 0, X - 1 do
                local k = cr + math.floor(x / F)
                c[k] = c[k] + diff[r + x]
                cnt[k] = cnt[k] + 1
            end
        end
        for k = 1, Xc * Yc do c[k] = c[k] / cnt[k] end
        gaussian.gaussian_blur_approx(c, model.params.compensation_radius / F, 4, model.isostasy_ctmp)
        local floor, min = math.floor, math.min
        for y = 0, Y - 1 do
            local cy = (y + 0.5) / F - 0.5
            if cy < 0 then cy = 0 elseif cy > Yc - 1 then cy = Yc - 1 end
            local y0 = floor(cy)
            local fy = cy - y0
            local y1 = min(y0 + 1, Yc - 1)
            local r0, r1 = y0 * Xc + 1, y1 * Xc + 1
            local r = y * X + 1
            for x = 0, X - 1 do
                local cx = (x + 0.5) / F - 0.5
                if cx < 0 then cx = 0 elseif cx > Xc - 1 then cx = Xc - 1 end
                local x0 = floor(cx)
                local fx = cx - x0
                local x1 = min(x0 + 1, Xc - 1)
                local a = c[r0 + x0] + (c[r0 + x1] - c[r0 + x0]) * fx
                local b = c[r1 + x0] + (c[r1 + x1] - c[r1 + x0]) * fx
                diff[r + x] = a + (b - a) * fy
            end
        end
    else
        gaussian.gaussian_blur_approx(diff, model.params.compensation_radius, 4, model.isostasy_tmp)
    end

    -- Adjust the terrain elevation towards equilibrium based on blurred differences
    for i = 1, X * Y do
        dem[i] = dem[i] + diff[i]
    end
end


local evol_model_mt = {
	erode = erode,
	diffuse = diffuse,
	flow = flow,
	reflow = reflow,
	uplift = uplift,
	noise = noise,
	isostasy = isostasy,
	define_isostasy = define_isostasy,
}

evol_model_mt.__index = evol_model_mt

local defaults = {
	K = 1,
	m = 0.5,
	d = 1,
	variable_erosion = false,
	sea_level = 0,
	uplift = 10,
	noise = 0.001,
	compensation_radius = 50,
}

local function EvolutionModel(params)
	params = params or {}
	local o = {params = params}
	for k, v in pairs(defaults) do
		if params[k] == nil then
			params[k] = v
		end
	end
	o.dem = params.dem
	return setmetatable(o, evol_model_mt)
end

return EvolutionModel
