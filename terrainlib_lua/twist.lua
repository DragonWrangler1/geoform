-- twist.lua
-- From mapgen_rivers by Gaël de Sailly (LGPLv3); modified for geoform by DragonWrangler1.

-- Compute flow boundaries from direction and river strength
local function get_bounds(dirs, rivers)
	local X, Y = dirs.X, dirs.Y
	local bounds_x, bounds_y = {X = X, Y = Y}, {X = X, Y = Y}

	for i = 1, X * Y do
		bounds_x[i], bounds_y[i] = 0, 0
	end

	for i = 1, X * Y do
		local dir, river = dirs[i], rivers[i]
		if dir == 1 then -- South (+Y)
			bounds_y[i] = river
		elseif dir == 2 then -- East (+X)
			bounds_x[i] = river
		elseif dir == 3 and i > X then -- North (-Y)
			bounds_y[i - X] = river
		elseif dir == 4 and i % X ~= 1 then -- West (-X)
			bounds_x[i - 1] = river
		end
	end

	return bounds_x, bounds_y
end

-- Perform flow twisting effect
local function twist(dirs, rivers, n)
	n = n or 5
	local X, Y = dirs.X, dirs.Y
	local bounds_x, bounds_y = get_bounds(dirs, rivers)
	local dn = 0.5 / n

	-- Initialize offset fields
	local function new_offset_field()
		local field = {X = X, Y = Y}
		for i = 1, X * Y do field[i] = 0 end
		return field
	end

	local offset_x, offset_y = new_offset_field(), new_offset_field()
	local alt_x, alt_y = new_offset_field(), new_offset_field()

	-- Relaxation iterations
	for iter = 1, n do
		for i = 1, X * Y do
			local ox, oy = offset_x[i], offset_y[i]

			if dirs[i] ~= 0 and rivers[i] > 1 then
				local sum_fx, sum_fy, sum_w = 0, 0, 0

				-- East
				if (i % X) ~= 0 then
					local b = bounds_x[i]
					sum_fx = sum_fx + b * (offset_x[i + 1] + 1)
					sum_fy = sum_fy + b * offset_y[i + 1]
					sum_w = sum_w + b
				end

				-- South
				if i + X <= X * Y then
					local b = bounds_y[i]
					sum_fx = sum_fx + b * offset_x[i + X]
					sum_fy = sum_fy + b * (offset_y[i + X] + 1)
					sum_w = sum_w + b
				end

				-- West
				if (i % X) ~= 1 then
					local b = bounds_x[i - 1]
					sum_fx = sum_fx + b * (offset_x[i - 1] - 1)
					sum_fy = sum_fy + b * offset_y[i - 1]
					sum_w = sum_w + b
				end

				-- North
				if i > X then
					local b = bounds_y[i - X]
					sum_fx = sum_fx + b * offset_x[i - X]
					sum_fy = sum_fy + b * (offset_y[i - X] - 1)
					sum_w = sum_w + b
				end

				if sum_w > 0 then
					local fx = (sum_fx / sum_w) - ox
					local fy = (sum_fy / sum_w) - oy
					local fd = math.sqrt(fx * fx + fy * fy)
					if fd > dn then
						local scale = dn / fd
						fx, fy = fx * scale, fy * scale
					end
					alt_x[i], alt_y[i] = ox + fx, oy + fy
				else
					alt_x[i], alt_y[i] = ox, oy
				end
			else
				alt_x[i], alt_y[i] = ox, oy
			end
		end

		offset_x, alt_x = alt_x, offset_x
		offset_y, alt_y = alt_y, offset_y
	end

	return offset_x, offset_y
end

return twist

