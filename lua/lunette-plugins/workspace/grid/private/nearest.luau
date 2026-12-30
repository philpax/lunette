-- Finds the free cell nearest an origin without scanning distant occupied cells.

local grid = require '@lunette-contracts/workspace-grid'
local workspaces = require '@lunette-contracts/workspaces'

export type Occupied = { [vector]: workspaces.Id }

-- Orders offsets at one distance: the origin's own depth and height first, then to the right, up, and towards the user.
local function before(x: number, y: number, z: number, best: vector): boolean
  local depth, bestDepth = math.abs(z), math.abs(best.z)
  if depth ~= bestDepth then
    return depth < bestDepth
  end
  local height, bestHeight = math.abs(y), math.abs(best.y)
  if height ~= bestHeight then
    return height < bestHeight
  end
  if x ~= best.x then
    return x > best.x
  end
  if y ~= best.y then
    return y > best.y
  end
  return z > best.z
end

local function nearest(occupied: Occupied, origin: vector): vector?
  if not occupied[origin] then
    return origin
  end
  local best: vector? = nil
  local distance = math.huge
  for radius = 1, grid.limit do
    local square = radius * radius
    -- Every cell on a later shell is at least this far away. Equal distances still need a tie-break.
    if square > distance then
      break
    end
    for z = -radius, radius do
      for y = -radius, radius do
        local yz = y * y + z * z
        -- Interior rows visit only the two x faces, since the previous shells already visited the interior.
        local step = if math.abs(z) == radius or math.abs(y) == radius then 1 else 2 * radius
        for x = -radius, radius, step do
          local candidateDistance = x * x + yz
          if candidateDistance <= distance then
            local cell = origin + vector.pack(x, y, z)
            if
              grid.isCell(cell)
              and not occupied[cell]
              and (candidateDistance < distance or not best or before(x, y, z, best))
            then
              best, distance = vector.pack(x, y, z), candidateDistance
            end
          end
        end
      end
    end
  end
  return if best then origin + best else nil
end

return nearest
