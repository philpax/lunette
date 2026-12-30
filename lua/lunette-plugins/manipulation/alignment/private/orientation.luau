-- Orientation alignment: yaw that faces the head or matches a nearby flat panel's heading, pitch that is upright, flat,
-- or matches a nearby flat panel's tilt, level roll, and a curved panel's bend axis turned onto another's, each where
-- the free rotation turns about its axis, and the guides of those that hold.
local facing = require '@lunette-plugins/manipulation/facing'
local shape = require './shape'

local orientation = {}

type Shape = shape.Shape
type Guide = shape.Guide

local UP = shape.UP
-- Roll has no steady meaning on a panel tilted further than this from upright, where it trades with yaw.
local ROLL_PITCH = math.rad(60)
-- The facing guide reaches no further than this many metres from the panel towards the head.
local SIGHT = 0.3
-- Alignments of one angle that lie within this many radians of each other are one.
local SAME = math.rad(0.05)
local FLAT = math.pi / 2

-- The angle that an alignment gives, and the reach in radians that it pulls from.
type Candidate = { value: number, reach: number }

-- The private implementation below the public functions.
local headYaw: (vector, shape.View) -> number?
local holds: (number, number) -> boolean
local pulled: (number, { Candidate }, boolean, shape.Tuning) -> number
local angled: (Shape, { Shape }, { number }, shape.View, shape.Subspace, shape.Tuning) -> Mat4?
local bent: (shape.Panel, Shape, Mat4?, { Shape }, { number }, shape.Subspace, shape.Tuning) -> Mat4?

-- The orientation with its yaw, pitch, and roll pulled to those of the nearby panels and the frame within the tuning,
-- and then its bend axis turned onto another curved panel's, where the free rotation allows each. `proposed` is the
-- target's shape, and `nearness` scales each panel's reach. Answers nil when the orientation stays as it is.
function orientation.snap(
  target: shape.Panel,
  proposed: Shape,
  others: { Shape },
  nearness: { number },
  view: shape.View,
  subspace: shape.Subspace,
  tuning: shape.Tuning
): Mat4?
  if #subspace.rotation == 0 then
    return nil
  end
  local turned = angled(proposed, others, nearness, view, subspace, tuning)
  if target.curve == 0 then
    return turned
  end
  return bent(target, proposed, turned, others, nearness, subspace, tuning)
end

-- The guides of the orientation alignments that hold at the final shape.
function orientation.guides(final: Shape, others: { Shape }, view: shape.View): { Guide }
  local guides: { Guide } = {}
  local centre = final.centre
  local flatTarget = final.curve == 0
  local head, toward = view.head, headYaw(centre, view)
  if head and toward and holds(shape.wrap(toward - final.yaw), 0) then
    local across = shape.flat(head - centre)
    local length = vector.magnitude(across)
    guides[#guides + 1] =
      { kind = 'facing', from = centre, to = centre + across / length * math.min(SIGHT, length / 2) }
  end
  if holds(final.pitch, 0) or holds(final.pitch, FLAT) or holds(final.pitch, -FLAT) then
    guides[#guides + 1] = { kind = 'level', from = centre - UP * final.height / 2, to = centre + UP * final.height / 2 }
  end
  for _, other in others do
    if
      flatTarget
      and other.curve == 0
      and (holds(shape.wrap(other.yaw - final.yaw), 0) or holds(other.pitch, final.pitch))
    then
      guides[#guides + 1] = { kind = 'plane', from = centre, to = other.centre }
    end
  end
  if math.abs(final.pitch) <= ROLL_PITCH and holds(shape.wrap(final.roll), 0) then
    local half = final.right * final.width / 2
    guides[#guides + 1] = { kind = 'level', from = centre - half, to = centre + half }
  end
  return guides
end

-- The yaw that faces the head, or nil without a tracked head or straight above or below it.
function headYaw(centre: vector, view: shape.View): number?
  local head = view.head
  local toward = if head then shape.flat(head - centre) else vector.zero
  return if vector.magnitude(toward) > 1e-6 then math.atan2(toward.x, toward.z) else nil
end

function holds(first: number, second: number): boolean
  return math.abs(first - second) < shape.HOLDS_ANGLE
end

-- The angle pulled towards the nearest candidate within its reach. The nearest candidate on the angle's other side
-- shares the space between them, so the angle crosses from one to the other without a jump. An earlier candidate wins
-- a tie.
function pulled(angle: number, candidates: { Candidate }, wrapped: boolean, tuning: shape.Tuning): number
  local best: Candidate?, offset = nil, math.huge
  for _, candidate in candidates do
    local difference = if wrapped then shape.wrap(candidate.value - angle) else candidate.value - angle
    if math.abs(difference) <= candidate.reach and math.abs(difference) < math.abs(offset) then
      best, offset = candidate, difference
    end
  end
  if not best then
    return angle
  end
  local reach, spacing = best.reach, math.huge
  for _, candidate in candidates do
    local difference = if wrapped then shape.wrap(candidate.value - angle) else candidate.value - angle
    local apart = math.abs(difference - offset)
    if difference * offset <= 0 and apart > SAME and apart < spacing then
      reach, spacing = shape.shared(best.reach, candidate.reach, apart), apart
    end
  end
  return angle + shape.pull(offset, reach, tuning.hold)
end

-- Whether the free rotation turns about the unit axis.
local function turnsAbout(subspace: shape.Subspace, about: vector): boolean
  local rotation = subspace.rotation
  return #rotation >= 3 or (#rotation == 1 and shape.parallel(rotation[1], about))
end

-- The orientation with its angles pulled, or nil when none moves.
function angled(
  proposed: Shape,
  others: { Shape },
  nearness: { number },
  view: shape.View,
  subspace: shape.Subspace,
  tuning: shape.Tuning
): Mat4?
  local yaw, pitch, roll = proposed.yaw, proposed.pitch, proposed.roll
  local flatTarget = proposed.curve == 0
  local toYaw, toPitch, toRoll = yaw, pitch, roll
  local reach = tuning.angle
  if turnsAbout(subspace, UP) then
    local candidates: { Candidate } = {}
    local toward = headYaw(proposed.centre, view)
    if toward then
      candidates[1] = { value = toward, reach = reach }
    end
    for index, other in others do
      if flatTarget and other.curve == 0 then
        candidates[#candidates + 1] = { value = other.yaw, reach = reach * nearness[index] }
      end
    end
    toYaw = pulled(yaw, candidates, true, tuning)
  end
  if turnsAbout(subspace, vector.create(math.cos(yaw), 0, -math.sin(yaw))) then
    local candidates: { Candidate } = {
      { value = 0, reach = reach },
      { value = FLAT, reach = reach },
      { value = -FLAT, reach = reach },
    }
    for index, other in others do
      if flatTarget and other.curve == 0 then
        candidates[#candidates + 1] = { value = other.pitch, reach = reach * nearness[index] }
      end
    end
    toPitch = pulled(pitch, candidates, false, tuning)
  end
  if math.abs(pitch) <= ROLL_PITCH and turnsAbout(subspace, proposed.front) then
    toRoll = roll + shape.pull(shape.wrap(-roll), reach, tuning.hold)
  end
  if toYaw == yaw and toPitch == pitch and toRoll == roll then
    return nil
  end
  return facing.fromAngles(toYaw, toPitch, toRoll)
end

-- A curved target's bend axis pulled onto a nearby curved panel's bend axis of the same radius, so the two can share
-- one cylinder. Answers the given orientation when no bend axis is within reach.
function bent(
  target: shape.Panel,
  proposed: Shape,
  turned: Mat4?,
  others: { Shape },
  nearness: { number },
  subspace: shape.Subspace,
  tuning: shape.Tuning
): Mat4?
  local own = if turned then shape.of(target, shape.posed(proposed.centre, turned)) else proposed
  local bend = own.bend
  if not bend then
    return turned
  end
  local best: vector?, smallest, reach = nil, math.huge, 0
  for index, other in others do
    local otherBend = other.bend
    if otherBend and shape.sameRadius(own, other) then
      local about = vector.cross(bend, otherBend)
      local angle = math.atan2(vector.magnitude(about), vector.dot(bend, otherBend))
      local limit = tuning.angle * nearness[index]
      if angle > shape.HOLDS_ANGLE and angle <= limit and angle < smallest then
        local axis = vector.normalize(about)
        if turnsAbout(subspace, axis) then
          best, smallest, reach = axis, angle, limit
        end
      end
    end
  end
  if not best then
    return turned
  end
  local angle = shape.pull(smallest, reach, tuning.hold)
  local from = turned or facing.orientation(target.pose)
  return lovr.math.newMat4():rotate(angle, vector.unpack(best)):mul(from)
end

return table.freeze(orientation)
