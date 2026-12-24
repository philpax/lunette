-- The gaps between other panels that equal spacing repeats: a row's horizontal gap between side edge midpoints, and a
-- column's vertical gap between one panel's top and the bottom of a panel over it. A panel keeps only the gap to its
-- nearest neighbour on each side, because a target beside it continues that row or column alone. A scene finds them
-- once.
local shape = require './shape'

local gaps = {}

type Shape = shape.Shape

export type Gap = { read from: vector, read to: vector, read length: number }
-- The gaps from a panel to its nearest neighbours.
export type Neighbours = { left: Gap?, right: Gap?, below: Gap?, above: Gap? }
export type Gaps = { read [Shape]: Neighbours }

local UP = shape.UP
-- A neighbour lies beside a panel when the gap between them points within this angle of the panel's right.
local SIDEWAYS = math.cos(math.rad(45))

local function shorter(kept: Gap?, found: Gap): Gap
  return if kept and kept.length <= found.length then kept else found
end

-- The gaps between the panels.
function gaps.of(shapes: { Shape }): Gaps
  local result: { [Shape]: Neighbours } = {}
  for _, given in shapes do
    result[given] = {}
  end
  for _, first in shapes do
    for _, second in shapes do
      if first ~= second then
        local across = shape.flat(second.left - first.rightEdge)
        if gaps.level(first, second) and gaps.beside(first, across, 1) and gaps.beside(second, across, 1) then
          local gap: Gap = { from = first.rightEdge, to = second.left, length = vector.magnitude(across) }
          result[first].right = shorter(result[first].right, gap)
          result[second].left = shorter(result[second].left, gap)
        end
        local space = second.lowest - first.highest
        if space > 1e-9 and gaps.stacked(first, second) then
          local gap: Gap = { from = first.top, to = first.top + UP * space, length = space }
          result[first].above = shorter(result[first].above, gap)
          result[second].below = shorter(result[second].below, gap)
        end
      end
    end
  end
  return result
end

-- Whether a horizontal gap from a panel's side points out of that side: its right for 1 and its left for -1.
function gaps.beside(from: Shape, across: vector, side: number): boolean
  local length, right = vector.magnitude(across), shape.flat(from.right)
  local rightLength = vector.magnitude(right)
  return length > 1e-9 and rightLength > 1e-9 and vector.dot(across / length, right / rightLength) * side > SIDEWAYS
end

-- Whether two panels share some height, as the panels of a row do.
function gaps.level(first: Shape, second: Shape): boolean
  return first.lowest < second.highest and second.lowest < first.highest
end

-- Panels stack when the horizontal distance between their centres is within half the wider one's width.
function gaps.stacked(first: Shape, second: Shape): boolean
  return vector.magnitude(shape.flat(first.centre - second.centre)) <= math.max(first.width, second.width) / 2
end

return table.freeze(gaps)
