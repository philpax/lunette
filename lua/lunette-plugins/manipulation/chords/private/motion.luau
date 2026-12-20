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

-- What a manipulation acts along, from the target's state at its start and the view from the head through the
-- target's position, its pivot. A move follows the ray's point on its line or plane, or on the view plane without a
-- constraint, a turn the angle that the ray's point on the view plane sweeps about the pivot, and a scale the distance
-- of that point from the pivot. `along` is the direction that a typed move goes along, and `axis` the axis that a turn
-- turns about. `line` and `plane` are an axis move's line and a plane move's normal.
export type Geometry = {
  read mode: modal.Mode,
  read start: TargetState,
  read view: facing.View,
  read line: vector?,
  read plane: vector?,
  read along: vector,
  read axis: vector,
  read constraint: interaction.Constraint,
}

-- A drag along a geometry's track from the point where it began. A turn counts the angle that the ray has swept
-- through, so it turns past half a turn.
export type Drag = {
  read from: vector,
  angle: number,
  turned: number,
}

-- A scale measures distances from the pivot of at least this fraction of the target's width, so a cursor that starts at
-- the pivot does not scale the target by a vast ratio.
local LEAST_REACH = 0.05

local FRAME_AXES: { read [number]: vector } =
  table.freeze { vector.pack(1, 0, 0), vector.pack(0, 1, 0), vector.pack(0, 0, 1) }

-- The three unit axes that a constraint follows: the target's own, or the workspace frame's.
function motion.axes(pose: Mat4, axes: modal.Axes): { read [number]: vector }
  if axes == 'frame' then
    return FRAME_AXES
  end
  local orientation = facing.orientation(pose)
  local result: { vector } = {}
  for index, unit in FRAME_AXES do
    local x, y, z = orientation:mul(unit.x, unit.y, unit.z, 0)
    result[index] = vector.normalize(vector.pack(x, y, z))
  end
  return table.freeze(result)
end

-- The two axes other than one, in cyclic order, so their cross product is the excluded axis.
local function across(axes: { read [number]: vector }, axis: number): (vector, vector)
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

-- The geometry of an operation under a constraint, from the target's state at the start and the view from the head
-- through its position, whose normal a free turn turns about. Answers nil when the state lacks what the operation
-- changes.
function motion.geometry(
  mode: modal.Mode,
  constraint: modal.Constraint,
  start: TargetState,
  view: facing.View
): Geometry?
  local pose = start.pose
  if pose == nil or (mode == 'scale' and start.scale == nil) then
    return nil
  end
  local axes = if constraint.kind == 'free' then motion.axes(pose, 'target') else motion.axes(pose, constraint.axes)
  if mode == 'scale' then
    return {
      mode = mode,
      start = start,
      view = view,
      along = axes[1],
      axis = view.normal,
      constraint = {
        run = function(_session: interaction.Session, state: TargetState): TargetState
          return { scale = state.scale }
        end,
        free = { translation = {}, rotation = {}, contentSize = false, curvature = false },
      },
    }
  elseif mode == 'rotate' then
    -- A turn within the plane that excludes an axis turns about that axis, as the axis key's turn does.
    local axis = if constraint.kind == 'free' then view.normal else axes[constraint.axis]
    return {
      mode = mode,
      start = start,
      view = view,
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
      view = view,
      line = line,
      along = line,
      axis = view.normal,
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
      view = view,
      plane = normal,
      along = first,
      axis = view.normal,
      constraint = poseConstraint({ u, v }, {}, function(from: Mat4, proposed: Mat4): Mat4
        return facing.onPlane(from, proposed, normal)
      end),
    }
  end
  -- A free move follows the cursor across the view plane, and a typed one goes along the target's x axis.
  return {
    mode = mode,
    start = start,
    view = view,
    along = axes[1],
    axis = view.normal,
    constraint = poseConstraint(nil, {}, function(from: Mat4, proposed: Mat4): Mat4
      return facing.place(facing.position(proposed), facing.orientation(from), facing.scale(from))
    end),
  }
end

-- Where a ray falls on a geometry's track as the head sees it: on an axis move's line, on a plane move's plane, or on
-- the view plane through the pivot for a free move, a turn, or a scale. A line or a plane that points at the head
-- maps the ray's travel across the view to depth, as `facing.rayOnLine` and `facing.rayOnPlane` state.
function motion.onTrack(geometry: Geometry, ray: Ray): vector
  local view, line, plane = geometry.view, geometry.line, geometry.plane
  if line then
    return facing.rayOnLine(view, line, ray.origin, ray.direction)
  elseif plane then
    return facing.rayOnPlane(view, plane, ray.origin, ray.direction)
  end
  return facing.rayOnView(view, ray.origin, ray.direction)
end

-- The angle wrapped into [-pi, pi).
local function wrap(angle: number): number
  return (angle + math.pi) % (2 * math.pi) - math.pi
end

-- Starts a drag from a point on a geometry's track.
function motion.begin(geometry: Geometry, from: vector): Drag
  return { from = from, angle = facing.viewAngle(geometry.view, from) or 0, turned = 0 }
end

-- The proposal that a drag makes at a point on its track, from the target's state at the start, and its amount: the
-- distance moved in metres, signed along an axis, the angle turned in degrees about the turn's axis, or the factor of a
-- scale. A turn turns about its axis by the angle that the ray swept about the pivot as the head sees it, positive for
-- an anticlockwise sweep where the axis points towards the head or lies across the view, as in Blender. A scale's
-- width is at least `least` metres.
function motion.propose(geometry: Geometry, drag: Drag, point: vector, least: number): (TargetState, number)
  local start = geometry.start
  local pose = start.pose :: Mat4
  local pivot = geometry.view.pivot
  if geometry.mode == 'scale' then
    local width = start.scale :: number
    local floor = width * LEAST_REACH
    local factor = math.max(vector.magnitude(point - pivot), floor)
      / math.max(vector.magnitude(drag.from - pivot), floor)
    local scaled = math.max(width * factor, least)
    return { scale = scaled }, scaled / width
  elseif geometry.mode == 'rotate' then
    local angle = facing.viewAngle(geometry.view, point)
    if angle then
      drag.turned += wrap(angle - drag.angle)
      drag.angle = angle
    end
    local turned = drag.turned * facing.sweep(geometry.view, geometry.axis)
    return { pose = facing.turn(pose, geometry.axis, turned) }, math.deg(turned)
  end
  local travel = point - drag.from
  local line = geometry.line
  local amount = if line then vector.dot(travel, line) else vector.magnitude(travel)
  return { pose = facing.place(pivot + travel, facing.orientation(pose), facing.scale(pose)) }, amount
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
    pose = facing.place(geometry.view.pivot + geometry.along * value, facing.orientation(pose), facing.scale(pose)),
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
