-- The gaps between other panels that equal spacing repeats: a row's horizontal gap between side edge midpoints, and a
-- column's vertical gap between one panel's top and the bottom of a panel over it. A scene finds them once, sorted by
-- length, so the gap nearest a length is a binary search away.
local shape = require './shape'

local gaps = {}

type Shape = shape.Shape

-- A gap from one panel's side to the other's, with its place in the order that the panels pair in, which settles a
-- tie between gaps equally near a length.
export type Gap = { read from: vector, read to: vector, read length: number, read order: number }
-- The rows' and the columns' gaps, each sorted by length and then order, with the longest of each, and for each panel
-- the unit horizontal direction to each panel beside its right.
export type Gaps = {
  read rows: { Gap },
  read columns: { Gap },
  read longestRow: number,
  read longestColumn: number,
  read neighbours: { [Shape]: { [Shape]: vector } },
}

local UP = shape.UP
-- A neighbour lies beside a panel when the gap between them points within this angle of the panel's right.
local SIDEWAYS = math.cos(math.rad(45))

-- The private implementation below the public functions.
local shorter: (Gap, Gap) -> boolean

-- The gaps between every two of the panels.
function gaps.of(shapes: { Shape }): Gaps
  local rows: { Gap } = {}
  local columns: { Gap } = {}
  local neighbours: { [Shape]: { [Shape]: vector } } = {}
  for _, first in shapes do
    for _, second in shapes do
      if first ~= second then
        local across = shape.flat(second.left - first.rightEdge)
        if gaps.beside(first, across, 1) and gaps.beside(second, across, 1) then
          local order = #rows + 1
          rows[order] = { from = first.rightEdge, to = second.left, length = vector.magnitude(across), order = order }
          local partners = neighbours[first] or {}
          partners[second] = vector.normalize(across)
          neighbours[first] = partners
        end
        local space = second.lowest - first.highest
        if space > 1e-9 and gaps.stacked(first, second) then
          local order = #columns + 1
          columns[order] = { from = first.top, to = first.top + UP * space, length = space, order = order }
        end
      end
    end
  end
  table.sort(rows, shorter)
  table.sort(columns, shorter)
  return {
    rows = rows,
    columns = columns,
    longestRow = if #rows > 0 then rows[#rows].length else 0,
    longestColumn = if #columns > 0 then columns[#columns].length else 0,
    neighbours = neighbours,
  }
end

-- The gap whose length is nearest the given one, the first in order of those equally near, or nil without a gap.
function gaps.nearest(sorted: { Gap }, length: number): Gap?
  local count = #sorted
  local low, high = 1, count + 1
  while low < high do
    local middle = (low + high) // 2
    if sorted[middle].length < length then
      low = middle + 1
    else
      high = middle
    end
  end
  -- The difference shrinks towards the length from either side, so the nearest gaps form a run on each side of it.
  local below, above = low - 1, low
  local least = math.huge
  if below >= 1 then
    least = math.abs(sorted[below].length - length)
  end
  if above <= count then
    least = math.min(least, math.abs(sorted[above].length - length))
  end
  local best: Gap? = nil
  while below >= 1 and math.abs(sorted[below].length - length) == least do
    if best == nil or sorted[below].order < best.order then
      best = sorted[below]
    end
    below -= 1
  end
  while above <= count and math.abs(sorted[above].length - length) == least do
    if best == nil or sorted[above].order < best.order then
      best = sorted[above]
    end
    above += 1
  end
  return best
end

-- Whether a horizontal gap from a panel's side points out of that side: its right for 1 and its left for -1.
function gaps.beside(from: Shape, across: vector, side: number): boolean
  local length, right = vector.magnitude(across), shape.flat(from.right)
  local rightLength = vector.magnitude(right)
  return length > 1e-9 and rightLength > 1e-9 and vector.dot(across / length, right / rightLength) * side > SIDEWAYS
end

-- Panels stack when the horizontal distance between their centres is within half the wider one's width.
function gaps.stacked(first: Shape, second: Shape): boolean
  return vector.magnitude(shape.flat(first.centre - second.centre)) <= math.max(first.width, second.width) / 2
end

function shorter(first: Gap, second: Gap): boolean
  return first.length < second.length or (first.length == second.length and first.order < second.order)
end

return table.freeze(gaps)
