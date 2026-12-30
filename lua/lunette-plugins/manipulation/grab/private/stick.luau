-- The thumbstick's axes during a grab. A deflection drives the axis it leans towards most, depth or yaw, until the
-- stick recentres, so a push that strays off its axis moves the target along that axis alone. The output starts from
-- zero at the dead zone's edge, so the smallest push makes the smallest step.
local picking = require '@lunette-plugins/interaction/picking'

local stick = {}

export type Axis = 'depth' | 'yaw'

-- Answers the axis that the deflection drives, which the caller passes back as `held` next time, and that axis's
-- output from -1 to 1. A stick within the dead zone on both axes has recentred, and drives nothing.
function stick.read(held: Axis?, x: number, y: number, dead: number): (Axis?, number)
  local across, along = math.abs(x), math.abs(y)
  if across <= dead and along <= dead then
    return nil, 0
  end
  local axis: Axis = held or (if across > along then 'yaw' else 'depth')
  return axis, picking.deadZone(if axis == 'yaw' then x else y, dead)
end

return stick
