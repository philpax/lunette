-- Turns the motion of a held press into steps of the cube cursor. A step is a whole tile, and it holds until the motion
-- passes the edge of the tile by a margin, so an unsteady hand at an edge does not flicker between two tiles.
local drag = {}

export type Drag = {
  -- The cell that the press began on, moved by any step that did not come from the motion.
  base: vector,
  -- The steps that the motion has made.
  steps: vector,
  -- Where the press landed, in the switcher's space.
  read start: vector,
  -- Where the hand was at the press, for an interactor whose hand also moves the cursor in depth.
  read hand: vector?,
}

-- How far past the middle between two tiles a motion goes before it steps, in tiles.
local MARGIN = 0.12
-- The farthest that one press moves the cursor on an axis, in tiles. A ray that grazes the plane would otherwise throw
-- the cursor away.
local FARTHEST = 12
-- A ray closer to the plane than this, as the part of its direction across the plane, gives no point on it.
local GRAZING = 0.15

function drag.new(cell: vector, start: vector, hand: vector?): Drag
  return { base = cell, steps = vector.zero, start = start, hand = hand }
end

local function snap(held: number, wanted: number): number
  if math.abs(wanted - held) <= 0.5 + MARGIN then
    return held
  end
  return math.clamp(math.round(wanted), -FARTHEST, FARTHEST)
end

-- Where a ray meets the plane through the press that faces the user, or nil for a ray that misses or grazes it.
function drag.onPlane(held: Drag, origin: vector, direction: vector): vector?
  if math.abs(direction.z) < GRAZING then
    return nil
  end
  local distance = (held.start.z - origin.z) / direction.z
  return if distance > 0 then origin + direction * distance else nil
end

-- Follows a point across the plane, and a hand in depth by `depth` metres to the tile.
function drag.follow(held: Drag, point: vector?, hand: vector?, pitch: number, depth: number): ()
  local x, y, z = held.steps.x, held.steps.y, held.steps.z
  if point then
    x = snap(x, (point.x - held.start.x) / pitch)
    y = snap(y, (point.y - held.start.y) / pitch)
  end
  local from = held.hand
  if hand and from then
    z = snap(z, (hand.z - from.z) / depth)
  end
  held.steps = vector.pack(x, y, z)
end

function drag.cell(held: Drag): vector
  return held.base + held.steps
end

return drag
