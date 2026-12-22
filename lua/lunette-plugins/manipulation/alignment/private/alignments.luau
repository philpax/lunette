-- The position alignments that a snap chooses among. Each is a move of the target's centre along a unit normal by an
-- offset, with the reach that it pulls from, a residual that measures it at a target centre, which is zero where it
-- holds, and guides that show it at the final shape. An alignment records the geometry that its residual and guides
-- read rather than closing over it, so finding the alignments of a proposal creates no functions.
local shape = require './shape'
local gaps = require './gaps'

local alignments = {}

type Guide = shape.Guide
type Gap = gaps.Gap

-- A linear alignment meets a value along its normal from the target's centre at `start`, so its residual follows a
-- move exactly. The others measure a gap, whose residual turns with the move, so a move is checked against it.
export type Alignment =
  -- An edge or the centre of the target meets the other panel's at `value` along the normal.
  {
    kind: 'edge',
    normal: vector,
    offset: number,
    reach: number,
    start: vector,
    value: number,
    other: vector,
    guide: shape.GuideKind,
  }
  -- The target's centre meets the plane of a flat panel centred at `other`.
  | { kind: 'plane', normal: vector, offset: number, reach: number, start: vector, other: vector }
  -- The target over or under another panel, whose facing edge is at `from`, by a column's gap that ends at `value`.
  | {
    kind: 'column',
    normal: vector,
    offset: number,
    reach: number,
    start: vector,
    gap: Gap,
    from: vector,
    value: number,
  }
  -- The target's side edge, `side` from its centre, touches the other panel's side edge at `theirs`.
  | { kind: 'touching', normal: vector, offset: number, reach: number, side: vector, theirs: vector }
  -- The target's side edge, `side` from its centre, lies a row's gap from the other panel's side edge at `theirs`.
  | { kind: 'row', normal: vector, offset: number, reach: number, side: vector, theirs: vector, gap: Gap }
  -- The point on the target's bend axis `side` from its centre lies on the bend axis of a curved panel centred at
  -- `other`, which runs through `point` along `axis`.
  | {
    kind: 'cylinder',
    normal: vector,
    offset: number,
    reach: number,
    side: vector,
    point: vector,
    axis: vector,
    other: vector,
  }
  -- The target, whose side edges are `left` and `right` from its centre, centred between the right edge `first` of the
  -- panel on its left and the left edge `second` of the panel on its right.
  | {
    kind: 'between',
    normal: vector,
    offset: number,
    reach: number,
    left: vector,
    right: vector,
    first: vector,
    second: vector,
  }

local UP = shape.UP

-- Adds an alignment to the list.
function alignments.add(list: { Alignment }, found: Alignment): ()
  list[#list + 1] = found
end

-- The horizontal gap from another panel's point to the target's side edge, `side` from the target's centre.
function alignments.sideGap(centre: vector, side: vector, theirs: vector): vector
  return shape.flat(centre + side - theirs)
end

-- The part of the offset from a bend axis through the point along the unit axis to the target's point `side` from its
-- centre that crosses the axis.
function alignments.axisGap(centre: vector, side: vector, point: vector, axis: vector): vector
  local apart = centre + side - point
  return apart - axis * vector.dot(apart, axis)
end

-- The horizontal distance from the right edge of the panel on the target's left to the target's left edge.
function alignments.leftSpace(centre: vector, left: vector, first: vector): number
  return vector.magnitude(shape.flat(centre + left - first))
end

-- The horizontal distance from the target's right edge to the left edge of the panel on its right.
function alignments.rightSpace(centre: vector, right: vector, second: vector): number
  return vector.magnitude(shape.flat(second - (centre + right)))
end

-- The alignment's residual with the target's centre at the given point.
function alignments.residual(found: Alignment, centre: vector): number
  if found.kind == 'edge' or found.kind == 'plane' or found.kind == 'column' then
    return found.offset - vector.dot(centre - found.start, found.normal)
  elseif found.kind == 'touching' then
    return 0 - vector.magnitude(alignments.sideGap(centre, found.side, found.theirs))
  elseif found.kind == 'row' then
    return found.gap.length - vector.magnitude(alignments.sideGap(centre, found.side, found.theirs))
  elseif found.kind == 'cylinder' then
    return 0 - vector.magnitude(alignments.axisGap(centre, found.side, found.point, found.axis))
  else
    local before = alignments.leftSpace(centre, found.left, found.first)
    local after = alignments.rightSpace(centre, found.right, found.second)
    return (after - before) / 2
  end
end

-- Adds the guides that show the alignment at the final shape to the list.
function alignments.guides(found: Alignment, final: shape.Shape, list: { Guide }): ()
  if found.kind == 'edge' then
    -- The guide crosses the normal at the aligned value, from the target's centre line to the other's.
    local direction, value = found.normal, found.value
    list[#list + 1] = {
      kind = found.guide,
      from = final.centre + direction * (value - vector.dot(final.centre, direction)),
      to = found.other + direction * (value - vector.dot(found.other, direction)),
    }
  elseif found.kind == 'plane' or found.kind == 'cylinder' then
    list[#list + 1] = { kind = 'plane', from = final.centre, to = found.other }
  elseif found.kind == 'column' then
    local from = found.from
    list[#list + 1] = { kind = 'spacing', from = found.gap.from, to = found.gap.to }
    list[#list + 1] = { kind = 'spacing', from = from, to = from + UP * (found.value - vector.dot(from, UP)) }
  elseif found.kind == 'touching' then
    local edge = final.centre + found.side
    local half = final.up * final.height / 2
    list[#list + 1] = { kind = 'edge', from = edge - half, to = edge + half }
  elseif found.kind == 'row' then
    list[#list + 1] = { kind = 'spacing', from = found.gap.from, to = found.gap.to }
    list[#list + 1] = { kind = 'spacing', from = found.theirs, to = final.centre + found.side }
  else
    list[#list + 1] = { kind = 'spacing', from = found.first, to = final.centre + found.left }
    list[#list + 1] = { kind = 'spacing', from = final.centre + found.right, to = found.second }
  end
end

return table.freeze(alignments)
