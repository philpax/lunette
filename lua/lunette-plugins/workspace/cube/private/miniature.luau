-- Fits a workspace's panels and the pinned panels into a tile: their real poses and sizes relative to each other, scaled together, and turned
-- as one so that the arrangement faces the user. Poses are in metres about the middle of the tile.
local workspaces = require '@lunette-contracts/workspaces'

local miniature = {}

type Surface = workspaces.Panel

export type Item = { read surface: Surface, read pose: Mat4, read scale: number, read pinned: boolean }

-- The greatest scale, so a lone small panel does not look like a large one.
local LARGEST = 0.13
-- The turn is taken from the panels' fronts unless they cancel out below this part of their area, as around the user.
local AGREEMENT = 0.2

type Measured = {
  read surface: Surface,
  read pose: Mat4,
  read width: number,
  read height: number,
  read pinned: boolean,
}

local function measure(result: { Measured }, surfaces: { read [number]: Surface }, pinned: boolean): ()
  for _, surface in surfaces do
    local pose, width, height = surface.pose, surface.width, surface.height
    -- A toolkit panel reports itself dead while it is hidden, which the panels of every inactive workspace are.
    local ended = surface.dead and not surface.hidden
    if pose and width and height and width > 0 and height > 0 and not ended then
      table.insert(result, { surface = surface, pose = pose, width = width, height = height, pinned = pinned })
    end
  end
end

-- The turn about the vertical that brings the arrangement's front towards the user.
local function turnOf(panels: { Measured }): number
  local front, area = vector.zero, 0
  for _, panel in panels do
    local size = panel.width * panel.height
    local x, y, z = panel.pose:mul(0, 0, 1, 0)
    local normal = vector.normalize(vector.pack(x, y, z))
    front += vector.pack(normal.x, 0, normal.z) * size
    area += size
  end
  return if vector.magnitude(front) > area * AGREEMENT then -math.atan2(front.x, front.z) else 0
end

-- The items to draw, farthest first, and how many panels were left out because only `most` fit. The workspace's own
-- panels stay before the pinned ones, which every tile shows, and the largest of each stay.
function miniature.build(
  members: { read [number]: Surface },
  pinned: { read [number]: Surface },
  box: vector,
  most: number
): ({ Item }, number)
  local panels: { Measured } = {}
  measure(panels, members, false)
  measure(panels, pinned, true)
  local omitted = math.max(#panels - most, 0)
  if omitted > 0 then
    table.sort(panels, function(a: Measured, b: Measured): boolean
      if a.pinned ~= b.pinned then
        return b.pinned
      end
      return a.width * a.height > b.width * b.height
    end)
    for index = #panels, most + 1, -1 do
      panels[index] = nil
    end
  end
  if #panels == 0 then
    return {}, omitted
  end
  local turn = lovr.math.mat4():rotate(turnOf(panels), 0, 1, 0)
  local low, high = vector.one * math.huge, vector.one * -math.huge
  local turned: { Mat4 } = {}
  for index, panel in panels do
    local pose = lovr.math.mat4(turn):mul(panel.pose)
    turned[index] = pose
    for _, corner in { { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } } do
      local x, y, z = pose:mul(corner[1] * panel.width / 2, corner[2] * panel.height / 2, 0)
      local point = vector.pack(x, y, z)
      low, high = vector.min(low, point) :: vector, vector.max(high, point) :: vector
    end
  end
  local size, middle = high - low, (low + high) / 2
  local scale = LARGEST
  for _, axis in { 'x', 'y', 'z' } do
    local extent = (size :: any)[axis] :: number
    if extent > 1e-6 then
      scale = math.min(scale, ((box :: any)[axis] :: number) / extent)
    end
  end
  local placed: { { item: Item, depth: number } } = {}
  for index, panel in panels do
    local pose = turned[index]
    local position = (vector.pack(pose:getPosition()) - middle) * scale
    local kept = lovr.math.newMat4():translate(position):rotate(pose:getOrientation())
    local own = pose:getScale()
    table.insert(placed, {
      item = { surface = panel.surface, pose = kept, scale = scale * own, pinned = panel.pinned },
      depth = position.z,
    })
  end
  table.sort(placed, function(a: { item: Item, depth: number }, b: { item: Item, depth: number }): boolean
    return a.depth < b.depth
  end)
  local items: { Item } = {}
  for index, entry in placed do
    items[index] = entry.item
  end
  return items, omitted
end

return miniature
