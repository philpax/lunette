-- The motion of a slide over its duration: where each workspace is drawn along the travel and how opaque it is. Progress
-- runs from 0 to 1.
local motion = {}

local function smooth(low: number, high: number, value: number): number
  local t = math.clamp((value - low) / (high - low), 0, 1)
  return t * t * (3 - 2 * t)
end

-- The fraction of the travel behind the user, which starts and ends without a jerk.
function motion.travel(progress: number): number
  return smooth(0, 1, progress)
end

-- The outgoing workspace has faded before the incoming one is opaque, so neither is read through the other.
function motion.outgoing(progress: number): number
  return 1 - smooth(0, 0.65, progress)
end

function motion.incoming(progress: number): number
  return smooth(0.25, 0.9, progress)
end

return motion
