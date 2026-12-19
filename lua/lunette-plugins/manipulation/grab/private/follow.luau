-- The arithmetic of the rigid-follow grab: the target keeps the pose it had relative to the hand when the grab started,
-- the depth axis moves it along the ray within the reach limits, and a second hand scales it by the change in the
-- distance between the hands.
local vocabulary = require '@lunette-contracts/vocabulary'

local follow = {}

type Tuning = vocabulary.Tuning

-- One hand's hold on the target. `base` is the target's pose relative to the hand at the start, and `offset` is that
-- pose pushed `pushed` metres along the ray. `reach` is the target's depth along the ray at the start, and `origin` is
-- the hand's position then, which the dead zone measures from.
export type Hold = {
  read base: Mat4,
  read offset: Mat4,
  read pushed: number,
  read reach: number,
  read origin: vector,
  read moving: boolean,
}

-- The hand separation and the target's width when a second hand joined.
export type Scale = {
  read separation: number,
  read width: number,
}

local function holdOf(base: Mat4, offset: Mat4, pushed: number, reach: number, origin: vector, moving: boolean): Hold
  return table.freeze {
    base = base,
    offset = offset,
    pushed = pushed,
    reach = reach,
    origin = origin,
    moving = moving,
  }
end

function follow.hold(hand: Mat4, target: Mat4): Hold
  local base: Mat4 = lovr.math.newMat4(hand):invert():mul(target)
  return holdOf(
    base,
    lovr.math.newMat4(base),
    0,
    -select(3, base:getPosition()),
    vector.pack(hand:getPosition()),
    false
  )
end

-- Moves the hold along the ray by the depth axis's deflection over `dt` seconds, within the reach limits. Answers the
-- same hold when the deflection is within the dead zone or the limits stop it.
function follow.push(hold: Hold, deflection: number, dt: number, tuning: Tuning): Hold
  if dt <= 0 or math.abs(deflection) < tuning.scrollDeadZone then
    return hold
  end
  local wanted = hold.pushed + deflection * tuning.reachScale * dt
  local reach = math.max(tuning.reachMinimum, math.min(tuning.reachMaximum, hold.reach + wanted))
  local pushed = reach - hold.reach
  if pushed == hold.pushed then
    return hold
  end
  local offset = lovr.math.newMat4():translate(0, 0, -pushed):mul(hold.base)
  return holdOf(hold.base, offset, pushed, hold.reach, hold.origin, true)
end

-- Answers the hold and the pose the target follows. The target stays put, and the pose is nil, until the hand first
-- leaves the dead zone around where it started.
function follow.drag(hold: Hold, hand: Mat4, tuning: Tuning): (Hold, Mat4?)
  local current = hold
  if not hold.moving then
    local displacement = vector.pack(hand:getPosition()) - hold.origin
    if vector.dot(displacement, displacement) <= tuning.grabDeadZone ^ 2 then
      return hold, nil
    end
    current = holdOf(hold.base, hold.offset, hold.pushed, hold.reach, hold.origin, true)
  end
  return current, lovr.math.newMat4(hand):mul(current.offset)
end

-- Answers the distance between two hands, or nil when either position is unknown.
function follow.separation(first: vector?, second: vector?): number?
  if not first or not second then
    return nil
  end
  return vector.magnitude(first - second)
end

-- Answers the width that keeps the ratio of width to hand separation from when the second hand joined, no smaller than
-- the resize minimum, or nil while the separation is unknown or zero.
function follow.scale(start: Scale, separation: number?, tuning: Tuning): number?
  if not separation or separation <= 0 then
    return nil
  end
  return math.max(tuning.resizeMinimum, start.width * (separation / start.separation))
end

return follow
