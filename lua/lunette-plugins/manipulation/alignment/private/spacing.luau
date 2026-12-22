-- Equal spacing: the target beside another panel by that panel's gap to its neighbour on the far side, over or under
-- another panel by the gap of its column, or centred between its nearest panels on either side. Rows measure horizontal
-- gaps between side edge midpoints, so a row on an arc around the user spaces as a flat row does.
local shape = require './shape'
local gaps = require './gaps'
local alignments = require './alignments'
local position = require './position'

local spacing = {}

type Shape = shape.Shape
type Gaps = gaps.Gaps
type Alignment = alignments.Alignment

local UP = shape.UP

-- The private implementation below the public functions.
local row: ({ Alignment }, Shape, Shape, gaps.Neighbours, number, number) -> ()
local column: ({ Alignment }, Shape, Shape, gaps.Neighbours, number, number) -> ()

-- Adds the target's spacing alignments against the other panel within the limit, with the reach they pull from.
function spacing.against(
  list: { Alignment },
  target: Shape,
  other: Shape,
  found: Gaps,
  limit: number,
  reach: number
): ()
  local neighbours = found[other]
  row(list, target, other, neighbours, limit, reach)
  column(list, target, other, neighbours, limit, reach)
end

-- Adds the target centred between the nearest panel on its left and the nearest on its right, which pull from the full
-- reach scaled by how near the farther of them is.
function spacing.between(
  list: { Alignment },
  target: Shape,
  others: { Shape },
  nearness: { number },
  limit: number,
  full: number
): ()
  local centre = target.centre
  local left, right = target.left - centre, target.rightEdge - centre
  local first: Shape?, before = nil, math.huge
  local second: Shape?, after = nil, math.huge
  local nearFirst, nearSecond = 0, 0
  for index, other in others do
    if gaps.level(target, other) then
      local toLeft, toRight = shape.flat(target.left - other.rightEdge), shape.flat(other.left - target.rightEdge)
      if gaps.beside(other, toLeft, 1) and vector.magnitude(toLeft) < before then
        first, before, nearFirst = other, vector.magnitude(toLeft), nearness[index]
      elseif gaps.beside(other, toRight, 1) and vector.magnitude(toRight) < after then
        second, after, nearSecond = other, vector.magnitude(toRight), nearness[index]
      end
    end
  end
  if first and second then
    local offset = (after - before) / 2
    local across = shape.flat(second.left - first.rightEdge)
    if math.abs(offset) <= limit and gaps.beside(first, across, 1) and gaps.beside(second, across, 1) then
      alignments.add(list, {
        kind = 'between',
        normal = vector.normalize(across),
        offset = offset,
        reach = full * math.min(nearFirst, nearSecond),
        left = left,
        right = right,
        first = first.rightEdge,
        second = second.left,
      })
    end
  end
end

-- The target beside the other panel by the gap on the other's far side: side 1 puts it to the other's right.
function row(
  list: { Alignment },
  target: Shape,
  other: Shape,
  neighbours: gaps.Neighbours,
  limit: number,
  reach: number
): ()
  for side = 1, -1, -2 do
    local kept = if side == 1 then neighbours.left else neighbours.right
    local offset = (if side == 1 then target.left else target.rightEdge) - target.centre
    local theirs = if side == 1 then other.rightEdge else other.left
    local now = alignments.sideGap(target.centre, offset, theirs)
    if kept and gaps.level(target, other) and gaps.beside(other, now, side) then
      local normal, moved = position.gap(kept.length, now, now, limit)
      if normal then
        alignments.add(list, {
          kind = 'row',
          normal = normal,
          offset = moved,
          reach = reach,
          side = offset,
          theirs = theirs,
          gap = kept,
        })
      end
    end
  end
end

-- The target over or under the other panel that it stacks with, by the gap on the other's far side.
function column(
  list: { Alignment },
  target: Shape,
  other: Shape,
  neighbours: gaps.Neighbours,
  limit: number,
  reach: number
): ()
  if not gaps.stacked(target, other) then
    return
  end
  for side = 1, -1, -2 do
    local kept = if side == 1 then neighbours.below else neighbours.above
    local current = if side == 1 then target.lowest - other.highest else other.lowest - target.highest
    if kept and current > 0 then
      local value = if side == 1 then other.highest + kept.length else other.lowest - kept.length
      local offset = value - (if side == 1 then target.lowest else target.highest)
      if math.abs(offset) <= limit then
        alignments.add(list, {
          kind = 'column',
          normal = UP,
          offset = offset,
          reach = reach,
          start = target.centre,
          gap = kept,
          from = if side == 1 then other.top else other.bottom,
          value = value,
        })
      end
    end
  end
end

return table.freeze(spacing)
