-- Position alignment of a target against one other panel: edges and centres along the frame's up, and in the plane of
-- a parallel flat panel; coplanarity, which for curved panels is a shared bend axis; and side edges that touch. Each
-- alignment is a move of the target's centre along a normal.
local shape = require './shape'

local position = {}

type Shape = shape.Shape
type Guide = shape.Guide

-- One position alignment: the move along the unit normal by the offset that meets it, the residual that measures it
-- at a target centre, which is zero where it holds, and its guides at the final shape. A linear alignment's residual
-- follows a move exactly; a gap's turns with the move, so a move is checked against its residual.
export type Alignment = {
  normal: vector,
  offset: number,
  residual: (vector) -> number,
  guides: (Shape) -> { Guide },
}

local UP = shape.UP

-- The private implementation below the public functions.
local edges: ({ Alignment }, Shape, Shape, vector, number) -> ()
local touching: ({ Alignment }, Shape, Shape, number) -> ()
local cylinder: ({ Alignment }, Shape, Shape, number) -> ()

-- Adds the alignment that moves the target's centre along the unit normal until the value it measures, now `along`,
-- reaches `value`, unless the move exceeds the limit.
function position.linear(
  list: { Alignment },
  target: Shape,
  normal: vector,
  value: number,
  along: number,
  limit: number,
  guides: (Shape) -> { Guide }
): ()
  local offset = value - along
  if math.abs(offset) > limit then
    return
  end
  local start = target.centre
  list[#list + 1] = {
    normal = normal,
    offset = offset,
    residual = function(centre: vector): number
      return offset - vector.dot(centre - start, normal)
    end,
    guides = guides,
  }
end

-- Adds the alignment that moves the target until a gap that `measure` answers at a target centre has the wanted
-- length, unless the change exceeds the limit. A closed gap has no direction of its own, so it takes `across`.
function position.gap(
  list: { Alignment },
  target: Shape,
  measure: (vector) -> vector,
  wanted: number,
  across: vector,
  limit: number,
  guides: (Shape) -> { Guide }
): ()
  local now = measure(target.centre)
  local length = vector.magnitude(now)
  if math.abs(wanted - length) > limit then
    return
  end
  local open = length > 1e-9
  list[#list + 1] = {
    normal = if open then now / length else across,
    offset = if open then wanted - length else 0,
    residual = function(centre: vector): number
      return wanted - vector.magnitude(measure(centre))
    end,
    guides = guides,
  }
end

-- Whether two panels are flat and face along one line, so that they can share a plane.
function position.coplanar(target: Shape, other: Shape): boolean
  return target.curve == 0 and other.curve == 0 and shape.parallel(target.front, other.front)
end

-- Adds every alignment of the target against the other panel within the limit.
function position.against(list: { Alignment }, target: Shape, other: Shape, limit: number): ()
  edges(list, target, other, UP, limit)
  if position.coplanar(target, other) then
    edges(list, target, other, other.right, limit)
    if not shape.parallel(other.up, UP) then
      edges(list, target, other, other.up, limit)
    end
    local normal = other.front
    local along, value = vector.dot(target.centre, normal), vector.dot(other.centre, normal)
    position.linear(list, target, normal, value, along, limit, function(final: Shape): { Guide }
      return { { kind = 'plane', from = final.centre, to = other.centre } }
    end)
  else
    -- Panels that face different ways, such as on an arc, touch at their side edges. Coplanar panels touch through
    -- their edges in the plane instead.
    touching(list, target, other, limit)
  end
  cylinder(list, target, other, limit)
end

function edges(list: { Alignment }, target: Shape, other: Shape, direction: vector, limit: number): ()
  local mine = { shape.extent(target, direction) }
  local theirs = { shape.extent(other, direction) }
  for index = 1, 3 do
    for otherIndex = 1, 3 do
      local value = theirs[otherIndex]
      local kind: shape.GuideKind = if index == 2 and otherIndex == 2 then 'centre' else 'edge'
      -- The guide crosses the direction at the aligned value, from the target's centre line to the other's.
      position.linear(list, target, direction, value, mine[index], limit, function(final: Shape): { Guide }
        return {
          {
            kind = kind,
            from = final.centre + direction * (value - vector.dot(final.centre, direction)),
            to = other.centre + direction * (value - vector.dot(other.centre, direction)),
          },
        }
      end)
    end
  end
end

-- The target's left edge against the other's right, and its right edge against the other's left.
function touching(list: { Alignment }, target: Shape, other: Shape, limit: number): ()
  local across = shape.flat(other.right)
  if vector.magnitude(across) < 1e-9 then
    return
  end
  across = vector.normalize(across)
  for _, side in { 1, -1 } do
    local offset = (if side == 1 then target.left else target.rightEdge) - target.centre
    local theirs = if side == 1 then other.rightEdge else other.left
    position.gap(
      list,
      target,
      function(centre: vector): vector
        return shape.flat(centre + offset - theirs)
      end,
      0,
      across,
      limit,
      function(final: Shape): { Guide }
        local edge = final.centre + offset
        local half = final.up * final.height / 2
        return { { kind = 'edge', from = edge - half, to = edge + half } }
      end
    )
  end
end

-- A curved target on the other curved panel's cylinder: the same radius and bend axis.
function cylinder(list: { Alignment }, target: Shape, other: Shape, limit: number): ()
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
  local point: vector, direction: vector = otherPoint, otherBend
  position.gap(
    list,
    target,
    function(centre: vector): vector
      local apart = centre + offset - point
      return apart - direction * vector.dot(apart, direction)
    end,
    0,
    target.front,
    limit,
    function(final: Shape): { Guide }
      return { { kind = 'plane', from = final.centre, to = other.centre } }
    end
  )
end

return table.freeze(position)
