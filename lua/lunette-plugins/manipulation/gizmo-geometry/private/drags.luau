-- A drag of a gizmo's handle: where a ray or a point falls on the handle's track, the proposal that the drag makes, and
-- the constraint that keeps its session on the handle's degree of freedom.
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local layout = require './layout'
local hits = require './hits'

local drags = {}

type Handle = layout.Handle
type Placement = layout.Placement

-- A drag of one handle, measured against the placement at its start, so the target's motion does not feed back into
-- it. `from` is where the drag started on the handle's track. A turn counts the angle it has turned through, so it
-- turns past half a turn.
export type Drag = {
  read handle: Handle,
  read placement: Placement,
  read start: interaction.TargetState,
  read from: vector,
  angle: number,
  turned: number,
}

-- A ring seen more edge-on than this sine follows the point of the ray nearest the centre instead of the ring's plane.
local EDGE_ON = 0.1
-- A turn's point within this fraction of the size from the centre has no defined angle.
local CENTRE = 0.05

-- The unit direction of a handle's line: an arrow's axis, or the scale handle's diagonal.
local function lineOf(placement: Placement, which: Handle): vector
  if which.kind == 'move' then
    return placement.axes[which.axis]
  end
  return vector.normalize(placement.axes[1] - placement.axes[2])
end

-- The point of a line through `point` along the unit `along` nearest a ray with a unit direction, or nil for a ray
-- nearly parallel to the line.
local function nearLine(origin: vector, direction: vector, point: vector, along: vector): vector?
  local b = vector.dot(direction, along)
  local denominator = 1 - b * b
  if denominator < hits.PARALLEL then
    return nil
  end
  local offset = origin - point
  local t = (vector.dot(along, offset) - b * vector.dot(direction, offset)) / denominator
  return point + along * t
end

-- The point of a turn's plane that a point stands for: the point projected into the plane.
local function intoPlane(placement: Placement, axis: vector, point: vector): vector
  return point - axis * vector.dot(point - placement.centre, axis)
end

-- Where a point, such as a fingertip, falls on a handle's track: on an arrow's or the scale handle's line, in a plane
-- handle's plane, or in a ring's plane. Nil for the done handle, and for a point too near a ring's centre to give an
-- angle.
function drags.pointOn(placement: Placement, which: Handle, point: vector): vector?
  local kind, centre = which.kind, placement.centre
  if kind == 'move' or kind == 'scale' then
    local along = lineOf(placement, which)
    return centre + along * vector.dot(point - centre, along)
  elseif kind == 'plane' or kind == 'turn' then
    local projected = intoPlane(placement, placement.axes[which.axis], point)
    if kind == 'turn' and vector.magnitude(projected - centre) < CENTRE * placement.size then
      return nil
    end
    return projected
  end
  return nil
end

-- Where a ray with a unit direction falls on a handle's track, as `pointOn` answers for a point, or nil where the ray
-- runs too nearly along the track to follow.
function drags.rayOn(placement: Placement, which: Handle, origin: vector, direction: vector): vector?
  local kind, centre = which.kind, placement.centre
  if kind == 'move' or kind == 'scale' then
    return nearLine(origin, direction, centre, lineOf(placement, which))
  elseif kind == 'plane' then
    local normal = placement.axes[which.axis]
    local distance = hits.onPlane(origin, direction, centre, normal)
    return if distance then origin + direction * distance else nil
  elseif kind == 'turn' then
    local axis = placement.axes[which.axis]
    local distance = if math.abs(vector.dot(direction, axis)) >= EDGE_ON
      then hits.onPlane(origin, direction, centre, axis)
      else nil
    -- A ring seen edge-on follows the point of the ray nearest the centre.
    local point = if distance
      then origin + direction * distance
      else origin + direction * math.max(vector.dot(centre - origin, direction), 0)
    return drags.pointOn(placement, which, point)
  end
  return nil
end

-- How far a point lies off a handle's track: from an arrow's or the scale handle's line, from a plane handle's plane,
-- or from a ring's circle. A touch drag ends once its fingertip leaves the track.
function drags.offTrack(placement: Placement, which: Handle, point: vector): number
  local kind, centre = which.kind, placement.centre
  if kind == 'move' or kind == 'scale' then
    local along = lineOf(placement, which)
    local offset = point - centre
    return vector.magnitude(offset - along * vector.dot(offset, along))
  elseif kind == 'plane' then
    return math.abs(vector.dot(point - centre, placement.axes[which.axis]))
  elseif kind == 'turn' then
    local shape = layout.shape(placement, which)
    return hits.apartFrom(shape, point) + shape.reach
  end
  return math.huge
end

-- The angle of a point of a turn's plane about its axis.
local function angleOf(placement: Placement, which: Handle, point: vector): number
  local u, v = layout.across(placement.axes, which.axis)
  local offset = point - placement.centre
  return math.atan2(vector.dot(offset, v), vector.dot(offset, u))
end

-- Starts a drag of a handle from a point on its track, with the target's state at the start. Answers nil for the done
-- handle, which does not drag, and for a target whose state lacks what the handle changes.
function drags.begin(placement: Placement, which: Handle, start: interaction.TargetState, from: vector): Drag?
  local kind = which.kind
  if kind == 'done' or (kind == 'scale' and start.scale == nil) or (kind ~= 'scale' and start.pose == nil) then
    return nil
  end
  return {
    handle = which,
    placement = placement,
    start = start,
    from = from,
    angle = if kind == 'turn' then angleOf(placement, which, from) else 0,
    turned = 0,
  }
end

-- The angle wrapped into [-pi, pi).
local function wrap(angle: number): number
  return (angle + math.pi) % (2 * math.pi) - math.pi
end

-- The proposal that a drag makes at a point on its track, from the target's state at the start: an arrow moves the
-- target along its axis and a plane handle within its plane by the point's travel, a ring turns it about its axis
-- through its pivot by the angle the point turned, and the scale handle scales its width by the ratio of the point's
-- distance from the centre along its line, to no less than `least` metres.
function drags.propose(drag: Drag, point: vector, least: number): interaction.TargetState
  local which, placement, start = drag.handle, drag.placement, drag.start
  local kind = which.kind
  if kind == 'scale' then
    local along = lineOf(placement, which)
    local reference = vector.dot(drag.from - placement.centre, along)
    local reached = vector.dot(point - placement.centre, along)
    local width = start.scale :: number
    return { scale = if math.abs(reference) > 1e-9 then math.max(width * reached / reference, least) else width }
  end
  local pose = start.pose :: Mat4
  if kind == 'turn' then
    local angle = angleOf(placement, which, point)
    drag.turned += wrap(angle - drag.angle)
    drag.angle = angle
    return { pose = facing.turn(pose, placement.axes[which.axis], drag.turned) }
  end
  local travel = point - drag.from
  if kind == 'move' then
    local axis = placement.axes[which.axis]
    travel = axis * vector.dot(travel, axis)
  else
    local normal = placement.axes[which.axis]
    travel -= normal * vector.dot(travel, normal)
  end
  return { pose = facing.place(facing.position(pose) + travel, facing.orientation(pose), facing.scale(pose)) }
end

-- The constraint that keeps a drag's session on its handle's degree of freedom, and declares what it leaves free, so
-- an assist acts only along it. A proposal keeps only the component that the handle changes.
function drags.constraint(drag: Drag): interaction.Constraint
  local which, axes = drag.handle, drag.placement.axes
  local kind = which.kind
  if kind == 'scale' then
    return {
      run = function(_session: interaction.Session, state: interaction.TargetState): interaction.TargetState
        return { scale = state.scale }
      end,
      free = { translation = {}, rotation = {}, contentSize = false, curvature = false },
    }
  end
  local axis = axes[which.axis]
  local translation: { vector }, rotation: { vector }
  local keep: (Mat4, Mat4) -> Mat4
  if kind == 'move' then
    translation, rotation = { axis }, {}
    keep = function(from: Mat4, proposed: Mat4): Mat4
      return facing.onAxis(from, proposed, axis)
    end
  elseif kind == 'plane' then
    local u, v = layout.across(axes, which.axis)
    translation, rotation = { u, v }, {}
    keep = function(from: Mat4, proposed: Mat4): Mat4
      return facing.onPlane(from, proposed, axis)
    end
  else
    translation, rotation = {}, { axis }
    keep = function(from: Mat4, proposed: Mat4): Mat4
      return facing.aboutAxis(from, proposed, axis)
    end
  end
  return {
    run = function(session: interaction.Session, state: interaction.TargetState): interaction.TargetState
      local proposed, from = state.pose, session.start.pose
      return { pose = if proposed and from then keep(from, proposed) else nil }
    end,
    free = { translation = translation, rotation = rotation, scale = false, contentSize = false, curvature = false },
  }
end

return table.freeze(drags)
