-- The geometry of a keyboard manipulation: the track that the cursor's ray falls on for its operation and constraint,
-- the proposal that the ray's travel along that track makes, the proposal that a typed value makes, and the constraint
-- that keeps the session on its degree of freedom and declares what it leaves free. Every pose, position, and direction
-- is in the workspace frame.
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local modal = require './modal'

local motion = {}

type TargetState = interaction.TargetState

-- A ray with a unit direction.
export type Ray = {
  read origin: vector,
  read direction: vector,
}

-- What a manipulation acts along, from the target's state at its start. A move follows the ray's point on a line or a
-- plane through the pivot, a turn the angle of the ray's point in the plane normal to `axis` about the pivot, and a
-- scale the distance of the ray's point in the view plane from the pivot. `along` is the direction that a typed move
-- goes along, and `axis` the axis that a turn turns about. `free` and `line` are a free or an axis move's track.
export type Geometry = {
  read mode: modal.Mode,
  read start: TargetState,
  read pivot: vector,
  read normal: vector,
  read line: vector?,
  read along: vector,
  read axis: vector,
  read constraint: interaction.Constraint,
}

-- A drag along a geometry's track from the point where it began. A turn counts the angle it has turned through, so it
-- turns past half a turn.
export type Drag = {
  read from: vector,
  angle: number,
  turned: number,
}

-- A ray within this sine of running along a line or a plane falls on no point of it that it can follow.
local PARALLEL = 1e-3
-- A turn's plane seen more edge-on than this sine follows the point of the ray nearest the pivot instead.
local EDGE_ON = 0.1
-- A scale measures distances from the pivot of at least this fraction of the target's width, so a cursor that starts at
-- the pivot does not scale the target by a vast ratio.
local LEAST_REACH = 0.05

local FRAME_AXES: { vector } = { vector.pack(1, 0, 0), vector.pack(0, 1, 0), vector.pack(0, 0, 1) }

-- The three unit axes that a constraint follows: the target's own, or the workspace frame's.
function motion.axes(pose: Mat4, axes: modal.Axes): { vector }
  if axes == 'frame' then
    return FRAME_AXES
  end
  local orientation = facing.orientation(pose)
  local result: { vector } = {}
  for index, unit in FRAME_AXES do
    local x, y, z = orientation:mul(unit.x, unit.y, unit.z, 0)
    result[index] = vector.normalize(vector.pack(x, y, z))
  end
  return result
end

-- The two axes other than one, in cyclic order, so their cross product is the excluded axis.
local function across(axes: { vector }, axis: number): (vector, vector)
  return axes[axis % 3 + 1], axes[(axis + 1) % 3 + 1]
end

local function poseConstraint(
  translation: { vector }?,
  rotation: { vector },
  keep: (Mat4, Mat4) -> Mat4
): interaction.Constraint
  return {
    run = function(session: interaction.Session, state: TargetState): TargetState
      local proposed, from = state.pose, session.start.pose
      return { pose = if proposed and from then keep(from, proposed) else nil }
    end,
    free = { translation = translation, rotation = rotation, scale = false, contentSize = false, curvature = false },
  }
end

-- The geometry of an operation under a constraint, from the target's state at the start and the unit direction from
-- the target towards the viewer, which a free move's and a scale's view plane faces and a free turn turns about.
-- Answers nil when the state lacks what the operation changes.
function motion.geometry(mode: modal.Mode, constraint: modal.Constraint, start: TargetState, view: vector): Geometry?
  local pose = start.pose
  if pose == nil or (mode == 'scale' and start.scale == nil) then
    return nil
  end
  local pivot = facing.position(pose)
  local axes = if constraint.kind == 'free' then motion.axes(pose, 'target') else motion.axes(pose, constraint.axes)
  if mode == 'scale' then
    return {
      mode = mode,
      start = start,
      pivot = pivot,
      normal = view,
      along = axes[1],
      axis = view,
      constraint = {
        run = function(_session: interaction.Session, state: TargetState): TargetState
          return { scale = state.scale }
        end,
        free = { translation = {}, rotation = {}, contentSize = false, curvature = false },
      },
    }
  elseif mode == 'rotate' then
    -- A turn within the plane that excludes an axis turns about that axis, as the axis key's turn does.
    local axis = if constraint.kind == 'free' then view else axes[constraint.axis]
    return {
      mode = mode,
      start = start,
      pivot = pivot,
      normal = axis,
      along = axes[1],
      axis = axis,
      constraint = poseConstraint({}, { axis }, function(from: Mat4, proposed: Mat4): Mat4
        return facing.aboutAxis(from, proposed, axis)
      end),
    }
  end
  if constraint.kind == 'axis' then
    local line = axes[constraint.axis]
    return {
      mode = mode,
      start = start,
      pivot = pivot,
      normal = view,
      line = line,
      along = line,
      axis = view,
      constraint = poseConstraint({ line }, {}, function(from: Mat4, proposed: Mat4): Mat4
        return facing.onAxis(from, proposed, line)
      end),
    }
  elseif constraint.kind == 'plane' then
    local normal = axes[constraint.axis]
    local u, v = across(axes, constraint.axis)
    -- A typed move within a plane goes along the plane's first axis in x, y, z order, as in Blender.
    local first = if constraint.axis == 1 then axes[2] else axes[1]
    return {
      mode = mode,
      start = start,
      pivot = pivot,
      normal = normal,
      along = first,
      axis = view,
      constraint = poseConstraint({ u, v }, {}, function(from: Mat4, proposed: Mat4): Mat4
        return facing.onPlane(from, proposed, normal)
      end),
    }
  end
  -- A free move follows the cursor across the view plane, and a typed one goes along the target's x axis.
  return {
    mode = mode,
    start = start,
    pivot = pivot,
    normal = view,
    along = axes[1],
    axis = view,
    constraint = poseConstraint(nil, {}, function(from: Mat4, proposed: Mat4): Mat4
      return facing.place(facing.position(proposed), facing.orientation(from), facing.scale(from))
    end),
  }
end

-- The distance along a ray at which it meets the plane through a point with a unit normal, or nil for a ray that runs
-- along the plane or meets it behind its origin.
local function meets(ray: Ray, point: vector, normal: vector): number?
  local facingNormal = vector.dot(ray.direction, normal)
  if math.abs(facingNormal) < PARALLEL then
    return nil
  end
  local distance = vector.dot(point - ray.origin, normal) / facingNormal
  return if distance >= 0 then distance else nil
end

-- Where a ray falls on a geometry's track: the point of an axis move's line nearest the ray, the point where it meets
-- the plane of another move or a scale, or its point in a turn's plane. Nil where the ray runs too nearly along the
-- track to follow.
function motion.onTrack(geometry: Geometry, ray: Ray): vector?
  local pivot, line = geometry.pivot, geometry.line
  if line then
    local b = vector.dot(ray.direction, line)
    local denominator = 1 - b * b
    if denominator < PARALLEL then
      return nil
    end
    local offset = ray.origin - pivot
    local t = (vector.dot(line, offset) - b * vector.dot(ray.direction, offset)) / denominator
    return pivot + line * t
  end
  local normal = geometry.normal
  if geometry.mode == 'rotate' and math.abs(vector.dot(ray.direction, normal)) < EDGE_ON then
    -- A turn's plane seen edge-on follows the point of the ray nearest the pivot, projected into the plane.
    local nearest = ray.origin + ray.direction * math.max(vector.dot(pivot - ray.origin, ray.direction), 0)
    return nearest - normal * vector.dot(nearest - pivot, normal)
  end
  local distance = meets(ray, pivot, normal)
  return if distance then ray.origin + ray.direction * distance else nil
end

-- The angle of a point of a turn's plane about its axis, or nil for a point at the pivot.
local function angleOf(geometry: Geometry, point: vector): number?
  local offset = point - geometry.pivot
  local u = vector.cross(geometry.axis, if math.abs(geometry.axis.x) < 0.9 then FRAME_AXES[1] else FRAME_AXES[2])
  u = vector.normalize(u)
  local v = vector.cross(geometry.axis, u)
  local x, y = vector.dot(offset, u), vector.dot(offset, v)
  if math.abs(x) < 1e-9 and math.abs(y) < 1e-9 then
    return nil
  end
  return math.atan2(y, x)
end

-- The angle wrapped into [-pi, pi).
local function wrap(angle: number): number
  return (angle + math.pi) % (2 * math.pi) - math.pi
end

-- Starts a drag from a point on a geometry's track.
function motion.begin(geometry: Geometry, from: vector): Drag
  return { from = from, angle = angleOf(geometry, from) or 0, turned = 0 }
end

-- The proposal that a drag makes at a point on its track, from the target's state at the start, and its amount: the
-- distance moved in metres, signed along an axis, the angle turned in degrees, or the factor of a scale. A scale's
-- width is at least `least` metres.
function motion.propose(geometry: Geometry, drag: Drag, point: vector, least: number): (TargetState, number)
  local start = geometry.start
  local pose = start.pose :: Mat4
  if geometry.mode == 'scale' then
    local width = start.scale :: number
    local floor = width * LEAST_REACH
    local factor = math.max(vector.magnitude(point - geometry.pivot), floor)
      / math.max(vector.magnitude(drag.from - geometry.pivot), floor)
    local scaled = math.max(width * factor, least)
    return { scale = scaled }, scaled / width
  elseif geometry.mode == 'rotate' then
    local angle = angleOf(geometry, point)
    if angle then
      drag.turned += wrap(angle - drag.angle)
      drag.angle = angle
    end
    return { pose = facing.turn(pose, geometry.axis, drag.turned) }, math.deg(drag.turned)
  end
  local travel = point - drag.from
  local line = geometry.line
  local amount = if line then vector.dot(travel, line) else vector.magnitude(travel)
  return { pose = facing.place(geometry.pivot + travel, facing.orientation(pose), facing.scale(pose)) }, amount
end

-- The proposal that a typed value makes, from the target's state at the start, and its amount: a move of the value in
-- metres along the geometry's direction, a turn of the value in degrees about its axis, or a scale by the value as a
-- factor, at least `least` metres wide. A factor that is not positive leaves the width as it started.
function motion.typed(geometry: Geometry, value: number, least: number): (TargetState, number)
  local start = geometry.start
  local pose = start.pose :: Mat4
  if geometry.mode == 'scale' then
    local width = start.scale :: number
    if value <= 0 then
      return { scale = width }, 1
    end
    local scaled = math.max(width * value, least)
    return { scale = scaled }, scaled / width
  elseif geometry.mode == 'rotate' then
    return { pose = facing.turn(pose, geometry.axis, math.rad(value)) }, value
  end
  return {
    pose = facing.place(geometry.pivot + geometry.along * value, facing.orientation(pose), facing.scale(pose)),
  },
    value
end

-- The proposal that returns the components a geometry changes to the start, with no amount.
function motion.unchanged(geometry: Geometry): (TargetState, number)
  local start = geometry.start
  if geometry.mode == 'scale' then
    return { scale = start.scale }, 1
  end
  return { pose = start.pose }, 0
end

return table.freeze(motion)
