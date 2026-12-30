-- The fixed shapes that tiles are drawn from, each one mesh for a tile of unit size, so a tile costs one draw for each.
local volume = require './volume'

local meshes = {}

type Vertices = { { number } }
type Built = { vertices: Vertices, indices: { number } }

export type Meshes = {
  -- The outline of a floor with a plus sign on it, for a cell that is free.
  read free: Mesh,
  -- Thin corner brackets, for a tile that a pointer hovers.
  read hover: Mesh,
  -- Thick corner brackets outside the tile, for the cursor.
  read cursor: Mesh,
  -- The plate that a workspace's panels stand on.
  read floor: Mesh,
}

local CORNERS = { -1, 1 }

local function box(into: Built, centre: vector, size: vector): ()
  local half = size / 2
  for axis = 1, 3 do
    for _, sign in CORNERS do
      local function along(a: number, b: number): vector
        local parts = { 0, 0, 0 }
        parts[axis], parts[axis % 3 + 1], parts[(axis + 1) % 3 + 1] = sign, a, b
        return vector.pack(parts[1], parts[2], parts[3])
      end
      local normal = along(0, 0)
      local first = #into.vertices
      for _, corner in { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } } do
        local point = centre + along(corner[1], corner[2]) * half
        table.insert(into.vertices, { point.x, point.y, point.z, normal.x, normal.y, normal.z, 0, 0 })
      end
      for _, index in { 1, 2, 3, 1, 3, 4 } do
        table.insert(into.indices, first + index)
      end
    end
  end
end

-- Three bars at each corner of a cube with the given side, each as long and as thick as given.
local function brackets(into: Built, side: number, length: number, thickness: number): ()
  for _, x in CORNERS do
    for _, y in CORNERS do
      for _, z in CORNERS do
        local corner = vector.pack(x, y, z) * (side / 2)
        local inward = vector.pack(-x, -y, -z) * (length / 2)
        local thick = vector.one * thickness
        box(into, corner + vector.pack(inward.x, 0, 0), vector.pack(length + thickness, thick.y, thick.z))
        box(into, corner + vector.pack(0, inward.y, 0), vector.pack(thick.x, length + thickness, thick.z))
        box(into, corner + vector.pack(0, 0, inward.z), vector.pack(thick.x, thick.y, length + thickness))
      end
    end
  end
end

-- Makes the meshes, and answers them with the function that releases them.
function meshes.acquire(): (Meshes, () -> ())
  local made: { Mesh } = {}
  local function release(): ()
    for _, mesh in made do
      mesh:release()
    end
  end
  local function build(shape: (Built) -> ()): Mesh
    local built: Built = { vertices = {}, indices = {} }
    shape(built)
    local mesh = lovr.graphics.newMesh(built.vertices, { storage = 'gpu' })
    table.insert(made, mesh)
    mesh:setIndices(built.indices)
    return mesh
  end
  local ok, result = pcall(function(): Meshes
    return {
      free = build(function(into: Built): ()
        for _, side in CORNERS do
          box(into, vector.pack(0, -0.49, side * 0.44), vector.pack(0.9, 0.012, 0.016))
          box(into, vector.pack(side * 0.44, -0.49, 0), vector.pack(0.016, 0.012, 0.9))
        end
        -- The sign stands upright over the middle of the floor, so that it reads from the front at any height.
        box(into, volume.SIGN, vector.pack(0.2, 0.03, 0.012))
        box(into, volume.SIGN, vector.pack(0.03, 0.2, 0.012))
      end),
      hover = build(function(into: Built): ()
        brackets(into, 1.03, 0.2, 0.016)
      end),
      cursor = build(function(into: Built): ()
        brackets(into, 1.1, 0.3, 0.04)
      end),
      floor = build(function(into: Built): ()
        box(into, vector.pack(0, -0.49, 0), vector.pack(1, 0.02, 1))
      end),
    }
  end)
  if not ok then
    release()
    error(result, 0)
  end
  return result, release
end

return meshes
