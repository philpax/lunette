-- A drag of a gizmo's handle: where a ray or a point falls on the handle's track, the proposal that the drag makes, and
-- the constraint that keeps its session on the handle's degree of freedom. A point, such as a fingertip, drags on the
-- track itself. A ray drags on the track as its origin sees it, through the tracks of the facing library, so a track
-- that points at a ray from the head maps the ray's travel instead of a degenerate intersection.
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local layout = require './layout'
local hits = require './hits'

local drags = {}

type Handle = layout.Handle
type Placement = layout.Placement

-- A drag of one handle, measured against the placement at its start, so the target's motion does not feed back into
-- it. `from` is where the drag started on the handle's track. A drag that a ray drives has the `view` from the ray's
-- origin at its start through the handles' centre, on whose plane a ring's drag measures the ray. A ring seen near
-- edge on turns by the ray's travel along `tangent` on that plane instead. `reference` is a scale drag's distance from
-- the centre along its line at the start. A turn counts the angle it has turned through about its axis, so it turns
-- past half a turn.
export type Drag = {
  read handle: Handle,
  read placement: Placement,
  read start: interaction.TargetState,
  read from: vector,
  read view: facing.View?,
  read tangent: vector?,
  read reference: number,
  angle: number,
  turned: number,
}

-- A turn's point within this fraction of the size from the centre has no defined angle.
local CENTRE = 0.05
-- A ring's tangent that the eye sees shorter than this has no direction on the view plane.
local SEEN = 0.1

-- The unit direction of a handle's line: an arrow's axis, or the scale handle's diagonal.
local function lineOf(placement: Placement, which: Handle): vector
  if which.kind == 'move' then
    return placement.axes[which.axis]
  end
  return vector.normalize(placement.axes[1] - placement.axes[2])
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

-- Where a ray with a unit direction falls on a handle's track as the view sees it: on an arrow's or the scale handle's
-- line, in a plane handle's plane, or on the view plane for a ring.
local function rayOn(placement: Placement, which: Handle, view: facing.View, origin: vector, direction: vector): vector
  local kind = which.kind
  if kind == 'move' or kind == 'scale' then
    return facing.rayOnLine(view, lineOf(placement, which), origin, direction)
  elseif kind == 'plane' then
    return facing.rayOnPlane(view, placement.axes[which.axis], origin, direction)
  end
  return facing.rayOnView(view, origin, direction)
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

-- Whether a handle can drag a target with the state: the done handle does not drag, and a handle drags only a target
-- whose state has what it changes.
local function movable(which: Handle, start: interaction.TargetState): boolean
  local kind = which.kind
  return kind ~= 'done' and (kind ~= 'scale' or start.scale ~= nil) and (kind == 'scale' or start.pose ~= nil)
end

-- Starts a drag of a handle from a point on its track, with the target's state at the start. Answers nil for the done
-- handle, which does not drag, and for a target whose state lacks what the handle changes.
function drags.begin(placement: Placement, which: Handle, start: interaction.TargetState, from: vector): Drag?
  if not movable(which, start) then
    return nil
  end
  local kind = which.kind
  return {
    handle = which,
    placement = placement,
    start = start,
    from = from,
    reference = if kind == 'scale' then vector.dot(from - placement.centre, lineOf(placement, which)) else 0,
    angle = if kind == 'turn' then angleOf(placement, which, from) else 0,
    turned = 0,
  }
end

-- The direction on the view plane in which a ray's travel turns a ring seen near edge on, which the eye sees as a
-- segment across the centre. Of the two points of the ring behind the press, the one nearer the eye is the one the ray
-- met, and its tangent in the sense of a positive turn, as the eye sees it, is the direction. Where that tangent
-- points at the eye, the segment's direction, in the sense that the ring's nearest point moves, stands for it.
local function edgeTangent(placement: Placement, which: Handle, view: facing.View, pressed: vector): vector
  local axis = placement.axes[which.axis]
  local radius = layout.RING_RADIUS * placement.size
  local lateral = vector.normalize(vector.cross(axis, view.normal))
  local nearest = vector.normalize(view.normal - axis * vector.dot(view.normal, axis))
  local x = math.clamp(vector.dot(pressed - placement.centre, lateral), -radius, radius)
  local met = lateral * x + nearest * math.sqrt(radius * radius - x * x)
  local tangent = vector.cross(axis, met) / radius
  local seen = tangent - view.normal * vector.dot(tangent, view.normal)
  return if vector.magnitude(seen) < SEEN then lateral else vector.normalize(seen)
end

-- Starts a drag of a handle from a ray with a unit direction that pressed it, with the target's state at the start.
-- The ray's origin is the eye whose view the drag measures later rays against. Answers nil as `begin` does, and for a
-- ray whose origin lies at the handles' centre.
function drags.aim(
  placement: Placement,
  which: Handle,
  start: interaction.TargetState,
  origin: vector,
  direction: vector
): Drag?
  local view = facing.view(placement.centre, origin)
  if view == nil or not movable(which, start) then
    return nil
  end
  local kind = which.kind
  local from = rayOn(placement, which, view, origin, direction)
  local tangent: vector? = nil
  local angle = 0
  if kind == 'turn' then
    if math.abs(vector.dot(placement.axes[which.axis], view.normal)) < math.sin(facing.ALIGNED) then
      tangent = edgeTangent(placement, which, view, from)
    else
      angle = facing.viewAngle(view, from) or 0
    end
  end
  return {
    handle = which,
    placement = placement,
    start = start,
    from = from,
    view = view,
    tangent = tangent,
    -- A ray's point on a line seen end on is a depth, not a position, so the scale handle's travel counts from where
    -- the handle stands.
    reference = if kind == 'scale' then layout.BALL_DISTANCE * placement.size else 0,
    angle = angle,
    turned = 0,
  }
end

-- The angle wrapped into [-pi, pi).
local function wrap(angle: number): number
  return (angle + math.pi) % (2 * math.pi) - math.pi
end

-- The proposal that a drag makes from the target's state at the start, once its turn is counted: an arrow moves the
-- target along its axis and a plane handle within its plane by the travel from where the drag started on the track, a
-- ring turns it about its axis through its pivot by the angle the drag turned, and the scale handle scales its width
-- by the ratio of its distance from the centre along its line, to no less than `least` metres.
local function proposal(drag: Drag, point: vector, least: number): interaction.TargetState
  local which, placement, start = drag.handle, drag.placement, drag.start
  local kind = which.kind
  if kind == 'scale' then
    local reference = drag.reference
    local reached = reference + vector.dot(point - drag.from, lineOf(placement, which))
    local width = start.scale :: number
    return { scale = if math.abs(reference) > 1e-9 then math.max(width * reached / reference, least) else width }
  end
  local pose = start.pose :: Mat4
  if kind == 'turn' then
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

-- The proposal that a drag that a point drives makes at a point on its track. A ring turns by the angle the point
-- turned about its axis in the ring's plane.
function drags.propose(drag: Drag, point: vector, least: number): interaction.TargetState
  if drag.handle.kind == 'turn' then
    local angle = angleOf(drag.placement, drag.handle, point)
    drag.turned += wrap(angle - drag.angle)
    drag.angle = angle
  end
  return proposal(drag, point, least)
end

-- The proposal that a drag that a ray drives makes at a ray with a unit direction. A ring that faces the eye turns by
-- the angle that the ray swept about the centre as the eye sees it, signed by whether the ring's axis points towards
-- the eye, as in Blender, and a ring seen near edge on by the ray's travel along its tangent over its radius.
function drags.follow(drag: Drag, origin: vector, direction: vector, least: number): interaction.TargetState
  local view = assert(drag.view, 'gizmo: a ray follows only a drag that a ray started')
  local placement, which = drag.placement, drag.handle
  local point = rayOn(placement, which, view, origin, direction)
  if which.kind == 'turn' then
    local tangent = drag.tangent
    if tangent then
      local radius = layout.RING_RADIUS * placement.size
      drag.turned = vector.dot(point - drag.from, tangent) / radius
    elseif vector.magnitude(point - placement.centre) >= CENTRE * placement.size then
      local angle = facing.viewAngle(view, point) or drag.angle
      drag.turned += wrap(angle - drag.angle) * facing.sweep(view, placement.axes[which.axis])
      drag.angle = angle
    end
  end
  return proposal(drag, point, least)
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
