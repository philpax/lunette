-- Pure picking and scrolling arithmetic, exported so a `drive` hook picks and scrolls as the default does.

local vocabulary = require '@lunette-contracts/vocabulary'

local picking = {}

export type Surface = vocabulary.Surface
export type Tuning = vocabulary.Tuning

-- A stick deflection per axis, with the frame time and tuning that scale it.
export type Scroll = {
  read x: number,
  read y: number,
  read dt: number?,
  read tuning: Tuning,
  -- What to scale by, instead of the tuning's `scrollScale`.
  read scale: number?,
}

-- Rescales a deflection so the response starts at zero at the dead zone's edge.
function picking.deadZone(value: number, dead: number): number
  if value ~= value or not (dead < 1) or math.abs(value) <= dead then
    return 0
  end
  return (value < 0 and -1 or 1) * (math.abs(value) - dead) / (1 - dead)
end

-- Whether a surface takes input over another one: over the surface that it names in `above`, over that surface's frame,
-- and over what that surface takes input over in turn.
local function takesOver(surface: Surface, covering: Surface): boolean
  local grabTarget = covering.grabTarget
  local owner = if grabTarget then grabTarget(covering) else nil
  local under = surface.above
  while under do
    if under == covering or under == owner then
      return true
    end
    under = under.above
  end
  return false
end

-- The live surface hit within reach with the highest pick priority, and the nearest among those, or a surface behind it
-- that takes input over it. The direction need not be unit length.
function picking.pick(
  surfaces: { read [number]: Surface },
  origin: vector,
  direction: vector,
  reach: number
): (Surface?, number?, number?, number?)
  local length = direction:length()
  if not (length > 0) then
    return nil, nil, nil, nil
  end
  local ray = direction * (1 / length)
  local hit: Surface?, x: number?, y: number?, distance: number?
  local priority = -math.huge
  local raised: { { surface: Surface, x: number, y: number, distance: number } }? = nil
  for index = 1, #surfaces do
    local candidate = surfaces[index]
    if not candidate.dead then
      local cx, cy, cd = candidate:raycast(origin, ray)
      if cx and cy and cd and cd <= reach then
        if candidate.above then
          local list = raised or {}
          list[#list + 1] = { surface = candidate, x = cx, y = cy, distance = cd }
          raised = list
        end
        local rank = candidate.pickPriority or 0
        if rank > priority or (rank == priority and (not distance or cd < distance)) then
          hit, x, y, distance, priority = candidate, cx, cy, cd, rank
        end
      end
    end
  end
  -- Each step moves to a surface that takes input over the last one, so nested popups end at the innermost.
  local searching = raised ~= nil
  while searching do
    searching = false
    for _, candidate in raised or {} do
      if hit and candidate.surface ~= hit and takesOver(candidate.surface, hit) then
        hit, x, y, distance = candidate.surface, candidate.x, candidate.y, candidate.distance
        searching = true
        break
      end
    end
  end
  return hit, x, y, distance
end

-- The vertical axis flips, so a stick pushed up scrolls up.
function picking.scrollDelta(scroll: Scroll): (number, number)
  local tuning = scroll.tuning
  local scale = (scroll.scale or tuning.scrollScale) * (scroll.dt or 0)
  return picking.deadZone(scroll.x, tuning.scrollDeadZone) * scale,
    -picking.deadZone(scroll.y, tuning.scrollDeadZone) * scale
end

return picking
