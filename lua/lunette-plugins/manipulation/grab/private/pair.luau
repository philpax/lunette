-- Two interactors on one target. The target scales uniformly by the change in the distance between them, and two hands
-- also turn it about the workspace frame's up by the rotation of the line between them, flattened onto the plane
-- across the up.
local vocabulary = require '@lunette-contracts/vocabulary'

local pair = {}

export type Pair = {
  read separation: number,
  read width: number,
  -- Whether the interactors turn the target, as two hands do.
  read turns: boolean,
  -- The flattened line between the interactors at the last turn, or nil when they do not turn the target or the line
  -- has run along the up since. Turning starts from the first line that does not.
  read line: vector?,
}

local function flat(line: vector, up: vector): vector?
  local flattened = line - up * vector.dot(line, up)
  local length = vector.magnitude(flattened)
  return if length > 1e-6 then flattened / length else nil
end

-- Answers nil when the interactors are at one place, so that there is no separation to scale by.
function pair.start(first: vector, second: vector, width: number, up: vector, turns: boolean): Pair?
  local separation = vector.magnitude(second - first)
  if separation <= 0 then
    return nil
  end
  return table.freeze {
    separation = separation,
    width = width,
    turns = turns,
    line = if turns then flat(second - first, up) else nil,
  }
end

-- The width that keeps the ratio of width to separation from the start, no smaller than the resize minimum.
function pair.scale(start: Pair, first: vector, second: vector, tuning: vocabulary.Tuning): number?
  local separation = vector.magnitude(second - first)
  if separation <= 0 then
    return nil
  end
  return math.max(tuning.resizeMinimum, start.width * (separation / start.separation))
end

-- Answers the pair and the angle in radians that the line between the interactors turned about the up since the last
-- turn, positive counterclockwise seen from above.
function pair.turn(current: Pair, first: vector, second: vector, up: vector): (Pair, number)
  if not current.turns then
    return current, 0
  end
  local before = current.line
  local after = flat(second - first, up)
  local turned = table.freeze { separation = current.separation, width = current.width, turns = true, line = after }
  if not before or not after then
    return turned, 0
  end
  return turned, math.atan2(vector.dot(vector.cross(before, after), up), vector.dot(before, after))
end

return pair
