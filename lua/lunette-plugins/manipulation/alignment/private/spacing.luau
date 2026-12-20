-- Equal spacing: the target beside another panel by the gap of a row of other panels, over or under another panel by
-- the gap of a column, or centred between two panels beside each other. Rows measure horizontal gaps between side edge
-- midpoints, so a row on an arc around the user spaces as a flat row does.
local shape = require './shape'
local position = require './position'

local spacing = {}

type Shape = shape.Shape
type Guide = shape.Guide
type Alignment = position.Alignment

-- A gap between two neighbouring panels that equal spacing repeats, from one panel's side to the other's.
export type Gap = { read from: vector, read to: vector, read length: number }
export type Gaps = { read rows: { Gap }, read columns: { Gap } }

local UP = shape.UP
-- A neighbour lies beside a panel when the gap between them points within this angle of the panel's right.
local SIDEWAYS = math.cos(math.rad(45))

-- The private implementation below the public functions.
local beside: (Shape, vector, number) -> boolean
local stacked: (Shape, Shape) -> boolean
local row: ({ Alignment }, Shape, Shape, { Gap }, number) -> ()
local column: ({ Alignment }, Shape, Shape, { Gap }, number) -> ()

-- The gaps between the other panels, once for every alignment of one proposal.
function spacing.gaps(others: { Shape }): Gaps
  local rows: { Gap } = {}
  local columns: { Gap } = {}
  for _, first in others do
    for _, second in others do
      local across = shape.flat(second.left - first.rightEdge)
      if first ~= second and beside(first, across, 1) and beside(second, across, 1) then
        rows[#rows + 1] = { from = first.rightEdge, to = second.left, length = vector.magnitude(across) }
      end
      local _, _, top = shape.extent(first, UP)
      local bottom = shape.extent(second, UP)
      local space = bottom - top
      if first ~= second and space > 1e-9 and stacked(first, second) then
        columns[#columns + 1] = { from = first.top, to = first.top + UP * space, length = space }
      end
    end
  end
  return { rows = rows, columns = columns }
end

-- Adds the target's spacing alignments against the other panel within the limit.
function spacing.against(list: { Alignment }, target: Shape, other: Shape, gaps: Gaps, limit: number): ()
  row(list, target, other, gaps.rows, limit)
  column(list, target, other, gaps.columns, limit)
end

-- Adds the target centred between each two panels beside each other that it lies between.
function spacing.between(list: { Alignment }, target: Shape, others: { Shape }, limit: number): ()
  local leftOffset, rightOffset = target.left - target.centre, target.rightEdge - target.centre
  for _, first in others do
    for _, second in others do
      local span = shape.flat(second.left - first.rightEdge)
      local inside = first ~= second
        and beside(first, span, 1)
        and beside(second, span, 1)
        and beside(first, shape.flat(target.left - first.rightEdge), 1)
        and beside(second, shape.flat(second.left - target.rightEdge), 1)
      if inside then
        local function difference(centre: vector): number
          local before = vector.magnitude(shape.flat(centre + leftOffset - first.rightEdge))
          local after = vector.magnitude(shape.flat(second.left - (centre + rightOffset)))
          return (after - before) / 2
        end
        local offset = difference(target.centre)
        if math.abs(offset) <= limit then
          list[#list + 1] = {
            normal = vector.normalize(span),
            offset = offset,
            residual = difference,
            guides = function(final: Shape): { Guide }
              return {
                { kind = 'spacing', from = first.rightEdge, to = final.centre + leftOffset },
                { kind = 'spacing', from = final.centre + rightOffset, to = second.left },
              }
            end,
          }
        end
      end
    end
  end
end

-- Whether a horizontal gap from a panel's side points out of that side: its right for 1 and its left for -1.
function beside(from: Shape, across: vector, side: number): boolean
  local length, right = vector.magnitude(across), shape.flat(from.right)
  local rightLength = vector.magnitude(right)
  return length > 1e-9 and rightLength > 1e-9 and vector.dot(across / length, right / rightLength) * side > SIDEWAYS
end

-- Panels stack when the horizontal distance between their centres is within half the wider one's width.
function stacked(first: Shape, second: Shape): boolean
  return vector.magnitude(shape.flat(first.centre - second.centre)) <= math.max(first.width, second.width) / 2
end

-- The gap whose length is nearest the given one.
local function nearest(gaps: { Gap }, length: number): Gap?
  local best: Gap? = nil
  for _, candidate in gaps do
    if best == nil or math.abs(candidate.length - length) < math.abs(best.length - length) then
      best = candidate
    end
  end
  return best
end

-- The target beside the other panel by a row's gap: side 1 puts it to the other's right.
function row(list: { Alignment }, target: Shape, other: Shape, rows: { Gap }, limit: number): ()
  for _, side in { 1, -1 } do
    local offset = (if side == 1 then target.left else target.rightEdge) - target.centre
    local theirs = if side == 1 then other.rightEdge else other.left
    local function measure(centre: vector): vector
      return shape.flat(centre + offset - theirs)
    end
    local now = measure(target.centre)
    local reference = if beside(other, now, side) then nearest(rows, vector.magnitude(now)) else nil
    if reference then
      local kept: Gap = reference
      position.gap(list, target, measure, kept.length, now, limit, function(final: Shape): { Guide }
        return {
          { kind = 'spacing', from = kept.from, to = kept.to },
          { kind = 'spacing', from = theirs, to = final.centre + offset },
        }
      end)
    end
  end
end

-- The target over or under the other panel that it stacks with, by a column's gap.
function column(list: { Alignment }, target: Shape, other: Shape, columns: { Gap }, limit: number): ()
  if not stacked(target, other) then
    return
  end
  local low, _, high = shape.extent(target, UP)
  local otherLow, _, otherHigh = shape.extent(other, UP)
  for _, side in { 1, -1 } do
    local current = if side == 1 then low - otherHigh else otherLow - high
    local reference = if current > 0 then nearest(columns, current) else nil
    if reference then
      local kept: Gap = reference
      local value = if side == 1 then otherHigh + kept.length else otherLow - kept.length
      local from = if side == 1 then other.top else other.bottom
      position.linear(list, target, UP, value, if side == 1 then low else high, limit, function(_: Shape): { Guide }
        return {
          { kind = 'spacing', from = kept.from, to = kept.to },
          { kind = 'spacing', from = from, to = from + UP * (value - vector.dot(from, UP)) },
        }
      end)
    end
  end
end

return table.freeze(spacing)
