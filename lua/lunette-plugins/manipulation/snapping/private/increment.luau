-- Increment snapping: rounds a proposal's change from the session's start to whole steps within the session's
-- subspace. Movement rounds along each free direction, a free turn rounds its yaw, pitch, and roll in the workspace
-- frame, a turn about one free axis rounds its twist about that axis, scale rounds its width, and a resize drag rounds
-- each dimension of its content size.
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'

local increment = {}

-- The steps in metres, radians, metres of width, and units of content.
export type Steps = {
  read distance: number,
  read angle: number,
  read scale: number,
  read content: number,
}

local function round(value: number, step: number): number
  return math.floor(value / step + 0.5) * step
end

-- The angle wrapped into [-pi, pi).
local function wrap(angle: number): number
  return (angle + math.pi) % (2 * math.pi) - math.pi
end

-- The position whose change from the start rounds to steps along each free direction. A change outside the free
-- directions passes unchanged, so the session's own constraints still see it.
local function move(start: vector, proposed: vector, basis: { read [number]: vector }, step: number): vector
  local result = proposed
  local change = proposed - start
  for _, unit in basis do
    local along = vector.dot(change, unit)
    result += unit * (round(along, step) - along)
  end
  return result
end

local function turn(start: Mat4, proposed: Mat4, rotation: { read [number]: vector }, step: number): Mat4
  if #rotation == 0 then
    return facing.orientation(proposed)
  elseif #rotation == 1 then
    local axis = rotation[1]
    local twist = round(facing.twist(start, proposed, axis), step)
    return lovr.math.newMat4():rotate(twist, vector.unpack(axis)):mul(facing.orientation(start))
  end
  local yaw, pitch, roll = facing.angles(facing.orientation(start))
  local toYaw, toPitch, toRoll = facing.angles(facing.orientation(proposed))
  return facing.fromAngles(
    yaw + round(wrap(toYaw - yaw), step),
    math.clamp(pitch + round(toPitch - pitch, step), -math.pi / 2, math.pi / 2),
    roll + round(wrap(toRoll - roll), step)
  )
end

-- A width whose change from the start rounds to steps, and stays positive.
local function width(start: number, proposed: number, step: number): number
  local steps = round(proposed - start, step) / step
  while start + steps * step <= 0 do
    steps += 1
  end
  return start + steps * step
end

-- The proposal with its pose and scale rounded from the session's start, and the content size of a resize drag. Other
-- components pass unchanged.
function increment.apply(
  start: interaction.TargetState,
  state: interaction.TargetState,
  subspace: interaction.Subspace,
  steps: Steps,
  resizing: boolean
): interaction.TargetState
  local pose, from = state.pose, start.pose
  local scale, fromScale = state.scale, start.scale
  local size, fromSize = state.contentSize, start.contentSize
  local rounded: Mat4? = pose
  if pose and from then
    local position = move(facing.position(from), facing.position(pose), subspace.translation, steps.distance)
    rounded = facing.place(position, turn(from, pose, subspace.rotation, steps.angle), facing.scale(pose))
  end
  return {
    pose = rounded,
    scale = if scale and fromScale and subspace.scale then width(fromScale, scale, steps.scale) else scale,
    contentSize = if resizing
        and size
        and fromSize
      then {
        width = width(fromSize.width, size.width, steps.content),
        height = width(fromSize.height, size.height, steps.content),
      }
      else size,
    curvature = state.curvature,
  }
end

return table.freeze(increment)
