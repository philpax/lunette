-- Orientation alignment: yaw that faces the head or matches another flat panel's heading, pitch that is upright, flat,
-- or matches another flat panel's tilt, level roll, and a curved panel's bend axis turned onto another's, each where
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

type Candidate = { value: number, kind: shape.GuideKind, other: Shape? }

-- The private implementation below the public functions.
local yaws: (vector, { Shape }, shape.View, boolean) -> { Candidate }
local pitches: ({ Shape }, boolean) -> { Candidate }
local holds: (Candidate, number, boolean) -> boolean
local angled: (shape.Panel, { Shape }, shape.View, shape.Subspace, shape.Tuning) -> Mat4
local bent: (shape.Panel, Mat4, { Shape }, shape.Subspace, shape.Tuning) -> Mat4

-- The orientation with its yaw, pitch, and roll snapped within the tuning, and then its bend axis turned onto another
-- curved panel's, where the free rotation allows each.
function orientation.snap(
  target: shape.Panel,
  others: { Shape },
  view: shape.View,
  subspace: shape.Subspace,
  tuning: shape.Tuning
): Mat4
  return bent(target, angled(target, others, view, subspace, tuning), others, subspace, tuning)
end

-- The guides of the orientation alignments that hold at the final shape.
function orientation.guides(final: Shape, others: { Shape }, view: shape.View): { Guide }
  local guides: { Guide } = {}
  local centre = final.centre
  local flatTarget = final.curve == 0
  local head = view.head
  for _, candidate in yaws(centre, others, view, flatTarget) do
    local other = candidate.other
    if holds(candidate, final.yaw, true) then
      if other then
        guides[#guides + 1] = { kind = 'plane', from = centre, to = other.centre }
      elseif head then
        local toward = shape.flat(head - centre)
        local length = vector.magnitude(toward)
        local to = centre + toward / length * math.min(SIGHT, length / 2)
        guides[#guides + 1] = { kind = 'facing', from = centre, to = to }
      end
    end
  end
  for _, candidate in pitches(others, flatTarget) do
    local other = candidate.other
    if holds(candidate, final.pitch, false) then
      guides[#guides + 1] = if other
        then { kind = 'plane', from = centre, to = other.centre }
        else { kind = 'level', from = centre - UP * final.height / 2, to = centre + UP * final.height / 2 }
    end
  end
  if math.abs(final.pitch) <= ROLL_PITCH and math.abs(shape.wrap(final.roll)) < shape.HOLDS_ANGLE then
    local half = final.right * final.width / 2
    guides[#guides + 1] = { kind = 'level', from = centre - half, to = centre + half }
  end
  return guides
end

function yaws(centre: vector, others: { Shape }, view: shape.View, flatTarget: boolean): { Candidate }
  local list: { Candidate } = {}
  local head = view.head
  local toward = if head then shape.flat(head - centre) else vector.zero
  if vector.magnitude(toward) > 1e-6 then
    list[#list + 1] = { value = math.atan2(toward.x, toward.z), kind = 'facing' }
  end
  for _, other in others do
    if flatTarget and other.curve == 0 then
      list[#list + 1] = { value = other.yaw, kind = 'plane', other = other }
    end
  end
  return list
end

function pitches(others: { Shape }, flatTarget: boolean): { Candidate }
  local list: { Candidate } = {
    { value = 0, kind = 'level' },
    { value = math.pi / 2, kind = 'level' },
    { value = -math.pi / 2, kind = 'level' },
  }
  for _, other in others do
    if flatTarget and other.curve == 0 then
      list[#list + 1] = { value = other.pitch, kind = 'plane', other = other }
    end
  end
  return list
end

function holds(candidate: Candidate, angle: number, wrapped: boolean): boolean
  local difference = candidate.value - angle
  return math.abs(if wrapped then shape.wrap(difference) else difference) < shape.HOLDS_ANGLE
end

-- The candidate nearest the angle within the limit, or nil. An earlier candidate wins a tie.
local function nearest(angle: number, candidates: { Candidate }, limit: number, wrapped: boolean): number?
  local best: number?, gap = nil, limit
  for _, candidate in candidates do
    local difference = math.abs(if wrapped then shape.wrap(candidate.value - angle) else candidate.value - angle)
    if difference <= gap and (best == nil or difference < gap) then
      best, gap = candidate.value, difference
    end
  end
  return best
end

-- Whether the free rotation turns about the unit axis.
local function turnsAbout(subspace: shape.Subspace, about: vector): boolean
  local rotation = subspace.rotation
  return #rotation >= 3 or (#rotation == 1 and shape.parallel(rotation[1], about))
end

function angled(
  target: shape.Panel,
  others: { Shape },
  view: shape.View,
  subspace: shape.Subspace,
  tuning: shape.Tuning
): Mat4
  local turned = facing.orientation(target.pose)
  local yaw, pitch, roll = facing.angles(turned)
  local centre = facing.position(target.pose)
  local flatTarget = target.curve == 0
  local snapped = { yaw, pitch, roll }
  if turnsAbout(subspace, UP) then
    snapped[1] = nearest(yaw, yaws(centre, others, view, flatTarget), tuning.angle, true) or yaw
  end
  if turnsAbout(subspace, vector.pack(math.cos(yaw), 0, -math.sin(yaw))) then
    snapped[2] = nearest(pitch, pitches(others, flatTarget), tuning.angle, false) or pitch
  end
  local fx, fy, fz = turned:mul(0, 0, 1, 0)
  local front = vector.normalize(vector.pack(fx, fy, fz))
  if math.abs(pitch) <= ROLL_PITCH and turnsAbout(subspace, front) then
    snapped[3] = nearest(roll, { { value = 0, kind = 'level' } }, tuning.angle, true) or roll
  end
  if snapped[1] == yaw and snapped[2] == pitch and snapped[3] == roll then
    return turned
  end
  return facing.fromAngles(snapped[1], snapped[2], snapped[3])
end

-- A curved target's bend axis turned onto another curved panel's bend axis of the same radius, so the two can share
-- one cylinder.
function bent(
  target: shape.Panel,
  turned: Mat4,
  others: { Shape },
  subspace: shape.Subspace,
  tuning: shape.Tuning
): Mat4
  if target.curve == 0 then
    return turned
  end
  local own = shape.of(target, shape.posed(facing.position(target.pose), turned))
  local bend = own.bend
  if not bend then
    return turned
  end
  local best: Mat4?, smallest = nil, tuning.angle
  for _, other in others do
    local otherBend = other.bend
    if otherBend and shape.sameRadius(own, other) then
      local about = vector.cross(bend, otherBend)
      local angle = math.atan2(vector.magnitude(about), vector.dot(bend, otherBend))
      if angle > shape.HOLDS_ANGLE and angle <= smallest and turnsAbout(subspace, vector.normalize(about)) then
        local ax, ay, az = vector.unpack(vector.normalize(about))
        best, smallest = lovr.math.newMat4():rotate(angle, ax, ay, az):mul(turned), angle
      end
    end
  end
  return best or turned
end

return table.freeze(orientation)
