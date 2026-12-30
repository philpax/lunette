-- Position alignment of a target against one other panel: edges and centres along the frame's up, and in the plane of
-- a parallel flat panel; coplanarity, which for curved panels is a shared bend axis; and side edges that touch. Each
-- alignment is a move of the target's centre along a normal.
local shape = require './shape'
local alignments = require './alignments'

local position = {}

type Shape = shape.Shape
type Alignment = alignments.Alignment

local UP = shape.UP

-- The private implementation below the public functions.
local edges: ({ Alignment }, Shape, Shape, vector, number, number) -> ()
local touching: ({ Alignment }, Shape, Shape, number, number) -> ()
local cylinder: ({ Alignment }, Shape, Shape, number, number) -> ()

-- The move that brings a gap, `now` at the target's centre, to the wanted length: its unit normal and its offset, or
-- nil when the change exceeds the limit. A closed gap has no direction of its own, so it takes `across`.
function position.gap(wanted: number, now: vector, across: vector, limit: number): (vector?, number)
  local length = vector.magnitude(now)
  if math.abs(wanted - length) > limit then
    return nil, 0
  end
  if length > 1e-9 then
    return now / length, wanted - length
  end
  return across, 0
end

-- Whether two panels are flat and face along one line, so that they can share a plane.
function position.coplanar(target: Shape, other: Shape): boolean
  return target.curve == 0 and other.curve == 0 and shape.parallel(target.front, other.front)
end

-- Adds every alignment of the target against the other panel within the limit, with the reach they pull from.
function position.against(list: { Alignment }, target: Shape, other: Shape, limit: number, reach: number): ()
  edges(list, target, other, UP, limit, reach)
  if position.coplanar(target, other) then
    edges(list, target, other, other.right, limit, reach)
    if not shape.parallel(other.up, UP) then
      edges(list, target, other, other.up, limit, reach)
    end
    local normal = other.front
    local offset = vector.dot(other.centre, normal) - vector.dot(target.centre, normal)
    if math.abs(offset) <= limit then
      alignments.add(list, {
        kind = 'plane',
        normal = normal,
        offset = offset,
        reach = reach,
        start = target.centre,
        other = other.centre,
      })
    end
  else
    -- Panels that face different ways, such as on an arc, touch at their side edges. Coplanar panels touch through
    -- their edges in the plane instead.
    touching(list, target, other, limit, reach)
  end
  cylinder(list, target, other, limit, reach)
end

-- The target's lowest, middle, and highest along the direction against the other's: like with like, and an edge
-- against the opposite edge, where the panels abut. An edge does not align with a centre, which reads as no alignment
-- and would only make snaps more frequent.
function edges(list: { Alignment }, target: Shape, other: Shape, direction: vector, limit: number, reach: number): ()
  local low, middle, high = shape.extent(target, direction)
  local otherLow, otherMiddle, otherHigh = shape.extent(other, direction)
  for index = 1, 3 do
    local mine = if index == 1 then low elseif index == 2 then middle else high
    for otherIndex = 1, 3 do
      local value = if otherIndex == 1 then otherLow elseif otherIndex == 2 then otherMiddle else otherHigh
      local offset = value - mine
      if math.abs(offset) <= limit and (index == 2) == (otherIndex == 2) then
        alignments.add(list, {
          kind = 'edge',
          normal = direction,
          offset = offset,
          reach = reach,
          start = target.centre,
          value = value,
          other = other.centre,
          guide = if index == 2 and otherIndex == 2 then 'centre' else 'edge',
        })
      end
    end
  end
end

-- The target's left edge against the other's right, and its right edge against the other's left.
function touching(list: { Alignment }, target: Shape, other: Shape, limit: number, reach: number): ()
  local across = shape.flat(other.right)
  if vector.magnitude(across) < 1e-9 then
    return
  end
  across = vector.normalize(across)
  for side = 1, -1, -2 do
    local offset = (if side == 1 then target.left else target.rightEdge) - target.centre
    local theirs = if side == 1 then other.rightEdge else other.left
    local normal, moved = position.gap(0, alignments.sideGap(target.centre, offset, theirs), across, limit)
    if normal then
      alignments.add(
        list,
        { kind = 'touching', normal = normal, offset = moved, reach = reach, side = offset, theirs = theirs }
      )
    end
  end
end

-- A curved target on the other curved panel's cylinder: the same radius and bend axis.
function cylinder(list: { Alignment }, target: Shape, other: Shape, limit: number, reach: number): ()
  local bend, otherBend, bendPoint, otherPoint = target.bend, other.bend, target.bendPoint, other.bendPoint
  if
    not bend
    or not otherBend
    or not bendPoint
    or not otherPoint
    or not shape.sameRadius(target, other)
    or not shape.parallel(bend, otherBend)
  then
    return
  end
  local offset = bendPoint - target.centre
  local now = alignments.axisGap(target.centre, offset, otherPoint, otherBend)
  local normal, moved = position.gap(0, now, target.front, limit)
  if normal then
    alignments.add(list, {
      kind = 'cylinder',
      normal = normal,
      offset = moved,
      reach = reach,
      side = offset,
      point = otherPoint,
      axis = otherBend,
      other = other.centre,
    })
  end
end

return table.freeze(position)
