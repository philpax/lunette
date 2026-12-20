-- Equal spacing: the target beside another panel by the gap of a row of other panels, over or under another panel by
-- the gap of a column, or centred between two panels beside each other. Rows measure horizontal gaps between side edge
-- midpoints, so a row on an arc around the user spaces as a flat row does. A panel further from the target than the
-- longest gap and the limit takes no part in a row or a column, and the target pairs a panel on its left only with the
-- panels on its right at a distance that its distance from the first matches within the limit.
local shape = require './shape'
local gaps = require './gaps'
local alignments = require './alignments'
local position = require './position'

local spacing = {}

type Shape = shape.Shape
type Gaps = gaps.Gaps
type Alignment = alignments.Alignment

-- A panel on the target's right, with its place among the other panels and the horizontal distance from the target's
-- right edge to its left edge.
type Beside = { index: number, other: Shape, distance: number }

local UP = shape.UP
-- Rounding moves a computed offset by far less than this many metres per metre of distance, so a reach widened by it
-- keeps every alignment that the exact check accepts.
local SLACK = 1e-6

-- The private implementation below the public functions.
local row: ({ Alignment }, Shape, Shape, Gaps, number) -> ()
local column: ({ Alignment }, Shape, Shape, Gaps, number) -> ()
local nearer: (Beside, Beside) -> boolean
local earlier: (Beside, Beside) -> boolean
local from: ({ Beside }, number) -> number

-- Adds the target's spacing alignments against the other panel within the limit.
function spacing.against(list: { Alignment }, target: Shape, other: Shape, found: Gaps, limit: number): ()
  row(list, target, other, found, limit)
  column(list, target, other, found, limit)
end

-- Adds the target centred between each two panels beside each other that it lies between, in the order of the panel
-- on its left and then the panel on its right.
function spacing.between(list: { Alignment }, target: Shape, others: { Shape }, found: Gaps, limit: number): ()
  local centre = target.centre
  local left, right = target.left - centre, target.rightEdge - centre
  local seconds: { Beside } = {}
  for index, second in others do
    if gaps.beside(second, shape.flat(second.left - target.rightEdge), 1) then
      seconds[#seconds + 1] =
        { index = index, other = second, distance = alignments.rightSpace(centre, right, second.left) }
    end
  end
  if #seconds == 0 then
    return
  end
  table.sort(seconds, nearer)
  local matched: { Beside } = {}
  for _, first in others do
    local partners = found.neighbours[first]
    if partners and gaps.beside(first, shape.flat(target.left - first.rightEdge), 1) then
      local before = alignments.leftSpace(centre, left, first.rightEdge)
      local reach = 2 * limit + SLACK * (1 + before)
      table.clear(matched)
      for index = from(seconds, before - reach), #seconds do
        local second = seconds[index]
        if second.distance > before + reach then
          break
        end
        if partners[second.other] then
          matched[#matched + 1] = second
        end
      end
      table.sort(matched, earlier)
      for _, second in matched do
        local offset = (second.distance - before) / 2
        if math.abs(offset) <= limit then
          alignments.add(list, {
            kind = 'between',
            normal = partners[second.other],
            offset = offset,
            left = left,
            right = right,
            first = first.rightEdge,
            second = second.other.left,
          })
        end
      end
    end
  end
end

-- The target beside the other panel by a row's gap: side 1 puts it to the other's right.
function row(list: { Alignment }, target: Shape, other: Shape, found: Gaps, limit: number): ()
  for side = 1, -1, -2 do
    local offset = (if side == 1 then target.left else target.rightEdge) - target.centre
    local theirs = if side == 1 then other.rightEdge else other.left
    local now = alignments.sideGap(target.centre, offset, theirs)
    local length = vector.magnitude(now)
    -- No gap is longer than the longest, so a panel further than it and the limit is beyond every row's reach.
    local kept = if length - found.longestRow <= limit and gaps.beside(other, now, side)
      then gaps.nearest(found.rows, length)
      else nil
    if kept then
      local normal, moved = position.gap(kept.length, now, now, limit)
      if normal then
        alignments.add(
          list,
          { kind = 'row', normal = normal, offset = moved, side = offset, theirs = theirs, gap = kept }
        )
      end
    end
  end
end

-- The target over or under the other panel that it stacks with, by a column's gap.
function column(list: { Alignment }, target: Shape, other: Shape, found: Gaps, limit: number): ()
  if not gaps.stacked(target, other) then
    return
  end
  local low, high = target.lowest, target.highest
  local otherLow, otherHigh = other.lowest, other.highest
  for side = 1, -1, -2 do
    local current = if side == 1 then low - otherHigh else otherLow - high
    local kept = if current > 0 and current - found.longestColumn <= limit + SLACK * (1 + current)
      then gaps.nearest(found.columns, current)
      else nil
    if kept then
      local value = if side == 1 then otherHigh + kept.length else otherLow - kept.length
      local offset = value - (if side == 1 then low else high)
      if math.abs(offset) <= limit then
        alignments.add(list, {
          kind = 'column',
          normal = UP,
          offset = offset,
          start = target.centre,
          gap = kept,
          from = if side == 1 then other.top else other.bottom,
          value = value,
        })
      end
    end
  end
end

function nearer(first: Beside, second: Beside): boolean
  return first.distance < second.distance
end

function earlier(first: Beside, second: Beside): boolean
  return first.index < second.index
end

-- The first of the panels sorted by distance whose distance is at least the given one.
function from(sorted: { Beside }, least: number): number
  local low, high = 1, #sorted + 1
  while low < high do
    local middle = (low + high) // 2
    if sorted[middle].distance < least then
      low = middle + 1
    else
      high = middle
    end
  end
  return low
end

return table.freeze(spacing)
