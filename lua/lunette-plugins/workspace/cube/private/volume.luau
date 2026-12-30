-- The tiles that show around the cube cursor: which cells are visible, how opaque each is, and which one a ray or a
-- fingertip meets. Positions are in metres in the switcher's own space, whose origin is the middle of the volume, with x
-- to the right, y up, and z towards the user. The focus is the cell in the middle, which is fractional while it scrolls.
local volume = {}

export type Shape = {
  -- The side of a tile, and the distance between the middles of two adjacent tiles.
  read tile: number,
  read pitch: number,
  read thinning: number,
}

export type Tile = {
  cell: vector,
  centre: vector,
  -- How opaque the tile is, and how much of it is there regardless of what thins it, both from 0 to 1.
  opacity: number,
  presence: number,
  -- Metres from the eye.
  distance: number,
  -- Whether a workspace has the cell.
  occupied: boolean,
}

-- Every cell within this many tiles of the focus on each axis is fully present, and one beyond it fades over FADE tiles.
volume.REACH = 1
local FADE = 1.5
-- Tiles fainter than this are left out.
local LEAST = 0.08
-- A tile this near the eye is gone, and one beyond the second distance is unaffected.
local EYE_NEAR, EYE_CLEAR = 0.3, 0.45
-- A ray or a fingertip passes through a tile that is thinned below this part of its presence, so the cursor's tile can be
-- reached through the tiles in front of it.
local SOLID = 0.5
-- Where the sign of a free tile stands and half of what it takes for a hit, as fractions of the tile's side.
volume.SIGN = vector.pack(0, -0.3, 0)
local SIGN_HALF = vector.pack(0.16, 0.16, 0.1)

function volume.centre(shape: Shape, cell: vector, focus: vector): vector
  return (cell - focus) * shape.pitch
end

-- How present a cell is at an offset in tiles from the focus.
function volume.presence(offset: vector): number
  local function beyond(value: number): number
    return math.max(math.abs(value) - volume.REACH, 0)
  end
  local past = vector.magnitude(vector.pack(beyond(offset.x), beyond(offset.y), beyond(offset.z)))
  return math.clamp(1 - past / FADE, 0, 1)
end

-- How far a tile covers the cursor's tile as the eye sees them, from 0 to 1. A tile covers more the nearer it is to the
-- eye, because the cursor's tile looks smaller beside it.
function volume.covering(shape: Shape, centre: vector, cursor: vector, eye: vector): number
  local toward = cursor - eye
  local reach = vector.magnitude(toward)
  if reach < 1e-6 then
    return 0
  end
  local along = vector.dot(centre - eye, toward) / reach
  if along <= 0 or along > reach - shape.tile / 2 then
    return 0
  end
  local aside = vector.magnitude(centre - eye - toward * (along / reach))
  local radius = shape.tile * 0.6
  return math.clamp((radius + radius * along / reach - aside) / (radius * 0.5), 0, 1)
end

-- Writes the visible tiles into a list that the caller keeps, farthest first, so that translucent tiles blend over what
-- lies behind them. The volume and the fade bound its length. `occupied` holds the cells that have a workspace.
function volume.tiles(
  shape: Shape,
  focus: vector,
  cursor: vector,
  eye: vector,
  occupied: { read [vector]: unknown },
  into: { Tile }
): ()
  local count = 0
  local target = volume.centre(shape, cursor, focus)
  local reach = volume.REACH + FADE
  for x = math.ceil(focus.x - reach), math.floor(focus.x + reach) do
    for y = math.ceil(focus.y - reach), math.floor(focus.y + reach) do
      for z = math.ceil(focus.z - reach), math.floor(focus.z + reach) do
        local cell = vector.pack(x, y, z)
        local presence = volume.presence(cell - focus)
        local centre = volume.centre(shape, cell, focus)
        local distance = vector.magnitude(centre - eye)
        local opacity = presence
        if cell ~= cursor then
          opacity *= math.clamp((distance - EYE_NEAR) / (EYE_CLEAR - EYE_NEAR), 0, 1)
          opacity *= 1 - shape.thinning * volume.covering(shape, centre, target, eye)
        end
        if opacity >= LEAST then
          count += 1
          local tile = into[count]
          if not tile then
            tile = { occupied = false } :: any
            into[count] = tile
          end
          tile.cell, tile.centre, tile.opacity, tile.presence, tile.distance = cell, centre, opacity, presence, distance
          tile.occupied = occupied[cell] ~= nil
        end
      end
    end
  end
  for index = #into, count + 1, -1 do
    into[index] = nil
  end
  table.sort(into, function(a: Tile, b: Tile): boolean
    return a.distance > b.distance
  end)
end

-- The distance along a unit ray to an axis-aligned box about a centre, or nil. A ray that starts inside meets it at 0.
local function box(origin: vector, direction: vector, centre: vector, half: vector): number?
  local near, far = 0, math.huge
  local from = origin - centre
  for _, axis in { 'x', 'y', 'z' } do
    local at, along = (from :: any)[axis] :: number, (direction :: any)[axis] :: number
    local reach = (half :: any)[axis] :: number
    if math.abs(along) < 1e-9 then
      if math.abs(at) > reach then
        return nil
      end
    else
      local first, second = (-reach - at) / along, (reach - at) / along
      near = math.max(near, math.min(first, second))
      far = math.min(far, math.max(first, second))
    end
  end
  return if near <= far then near else nil
end

local function solid(tile: Tile): boolean
  return tile.opacity >= tile.presence * SOLID
end

-- What of a tile is drawn as a body: all of an occupied one and of the cursor's, which has a backing, and the sign of a
-- free one, through whose frame the tiles behind it are seen.
local function body(shape: Shape, tile: Tile, cursor: vector): (vector, vector)
  if tile.occupied or tile.cell == cursor then
    return tile.centre, vector.one * (shape.tile / 2)
  end
  return tile.centre + volume.SIGN * shape.tile, SIGN_HALF * shape.tile
end

-- The tile that a ray with a unit direction meets, and the distance to it. The nearest body comes first, so a workspace
-- seen through a free tile takes the ray. A ray that meets no body takes the frame of a free tile, first in the cursor's
-- layer, in which a drag moves, then elsewhere in the inner volume, and last beyond it.
function volume.hit(
  shape: Shape,
  tiles: { read [number]: Tile },
  cursor: vector,
  origin: vector,
  direction: vector
): (Tile?, number?)
  local found: Tile?, nearest: number, best = nil, math.huge, math.huge
  local half = vector.one * (shape.tile / 2)
  for _, tile in tiles do
    if not solid(tile) then
      continue
    end
    local centre, extent = body(shape, tile, cursor)
    local distance, rank = box(origin, direction, centre, extent), 0
    if not distance and not tile.occupied then
      distance = box(origin, direction, tile.centre, half)
      rank = if tile.presence < 1 then 3 elseif tile.cell.z == cursor.z then 1 else 2
    end
    if distance and (rank < best or (rank == best and distance < nearest)) then
      found, nearest, best = tile, distance, rank
    end
  end
  return found, if found then nearest else nil
end

-- The tile whose body holds a fingertip, and whether the fingertip is within a margin of any tile. The frame of a free
-- tile lets a fingertip through to the tiles behind it.
function volume.holding(
  shape: Shape,
  tiles: { read [number]: Tile },
  cursor: vector,
  point: vector,
  margin: number
): (Tile?, boolean)
  local near = false
  for _, tile in tiles do
    if not solid(tile) then
      continue
    end
    local centre, extent = body(shape, tile, cursor)
    local within = vector.abs(point - centre) - extent
    if math.max(within.x, within.y, within.z) <= 0 then
      return tile, true
    end
    local outside = vector.abs(point - tile.centre)
    near = near or math.max(outside.x, outside.y, outside.z) <= shape.tile / 2 + margin
  end
  return nil, near
end

return volume
