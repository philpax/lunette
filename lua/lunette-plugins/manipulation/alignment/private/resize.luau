-- Alignment of a resize that keeps the edges opposite the moving ones in place: each edge that the resize moves meets an
-- edge or the centre of another panel. A side edge aligns within the plane of a parallel flat panel, and a top or bottom
-- edge along the frame's up with any panel and within the plane of a parallel flat panel that is not upright. A curved
-- target's edge moves along its arc, so the size that aligns it is found by successive secants of the edge's position. The
-- size is pulled towards that one as a pose is towards its alignment.
local vocabulary = require '@lunette-contracts/vocabulary'
local curved = require '@lunette-plugins/graphics/curved-surface'
local shape = require './shape'
local alignments = require './alignments'
local position = require './position'

local resize = {}

type Shape = shape.Shape
type Panel = shape.Panel
type Guide = shape.Guide
type Alignment = alignments.Alignment
type Anchor = vocabulary.Anchor

-- The edges that a resize moves, while the opposite ones stay in place.
export type Edges = vocabulary.ResizeEdges

-- The snapped size in metres, and a guide for each alignment of a moved edge that holds at it.
export type Resized = {
  read width: number,
  read height: number,
  read guides: { Guide },
}

type Side = 'left' | 'right' | 'top' | 'bottom'
-- One value along a direction that a moved edge can meet, another panel's edge or centre, and the reach that it pulls
-- from.
type Candidate = { direction: vector, value: number, other: vector, reach: number }
-- A candidate within reach, and the signed distance from the moved edge to it.
type Near = { gap: number, candidate: Candidate }

-- How far a trial size differs when a secant measures how the edge moves with it, in metres.
local STEP = 1e-3
-- How many secants a curved edge takes at most to reach its value.
local SECANTS = 4
-- Values along one direction that lie within this many metres of each other are one.
local SAME = 1e-3

-- The private implementation below the public function.
local edgePoint: (Shape, Side) -> vector
local edgeAlong: (Anchor, number, number, Side, vector) -> number
local candidates: (Shape, { Shape }, { number }, boolean, number) -> { Candidate }
local shared: ({ Candidate }, Near, vector) -> number
local solve: (Anchor, number, number, Side, boolean, Candidate) -> number?

local function anchorOf(target: Panel, edges: Edges): Anchor
  return {
    pose = target.pose,
    width = target.width,
    height = target.height,
    curve = target.curve,
    axis = target.curveAxis,
    edges = edges,
  }
end

-- The shape that an anchored target has at a size.
local function sized(anchor: Anchor, width: number, height: number): Shape
  local pose = curved.anchored(anchor, width, height, anchor.curve)
  return shape.of({ pose = pose, width = width, height = height, curve = anchor.curve, curveAxis = anchor.axis }, pose)
end

-- The shape that a resize of the target to a size gives it.
function resize.shape(target: Panel, width: number, height: number, edges: Edges): Shape
  return sized(anchorOf(target, edges), width, height)
end

-- Snaps the moved edges of a resize of the target to the nearby panels' shapes, whose reach `nearness` scales. The target
-- is the panel at the start of the resize, and the width and height are the proposed size. The side edge snaps first,
-- and the top or bottom edge then snaps at the snapped width. Each takes the alignment that needs the smallest move
-- within reach.
function resize.snap(
  target: Panel,
  proposedWidth: number,
  proposedHeight: number,
  others: { Shape },
  nearness: { number },
  edges: Edges,
  tuning: shape.Tuning
): Resized
  local width, height = proposedWidth, proposedHeight
  local anchor = anchorOf(target, edges)
  local here = shape.of(target, target.pose)
  local moved: { { side: Side, list: { Candidate } } } = {}
  local function snapOne(side: Side?, horizontal: boolean): ()
    if side == nil then
      return
    end
    local list = candidates(here, others, nearness, horizontal, tuning.distance)
    table.insert(moved, { side = side, list = list })
    local point = edgePoint(sized(anchor, width, height), side)
    local near: { Near } = {}
    for _, candidate in list do
      local gap = candidate.value - vector.dot(point, candidate.direction)
      if math.abs(gap) <= candidate.reach then
        near[#near + 1] = { gap = gap, candidate = candidate }
      end
    end
    table.sort(near, function(first: Near, second: Near): boolean
      return math.abs(first.gap) < math.abs(second.gap)
    end)
    for _, entry in near do
      local start = if horizontal then width else height
      local size = solve(anchor, width, height, side, horizontal, entry.candidate)
      if size then
        local gap = math.abs(entry.gap)
        local part = if gap > 0 then shape.pull(gap, shared(list, entry, point), tuning.hold) / gap else 1
        local pulled = start + (size - start) * part
        if horizontal then
          width = pulled
        else
          height = pulled
        end
        return
      end
    end
  end
  snapOne(edges.horizontal, true)
  snapOne(edges.vertical, false)
  local final = sized(anchor, width, height)
  local guides: { Guide } = {}
  for _, entry in moved do
    local point = edgePoint(final, entry.side)
    for _, candidate in entry.list do
      if math.abs(vector.dot(point, candidate.direction) - candidate.value) < shape.HOLDS then
        local alignment: Alignment = {
          kind = 'edge',
          normal = candidate.direction,
          offset = 0,
          reach = candidate.reach,
          start = final.centre,
          value = candidate.value,
          other = candidate.other,
          guide = 'edge',
        }
        alignments.guides(alignment, final, guides)
      end
    end
  end
  return { width = width, height = height, guides = guides }
end

-- The midpoint of one of a shape's edges.
function edgePoint(given: Shape, side: Side): vector
  return if side == 'left'
    then given.left
    elseif side == 'right' then given.rightEdge
    elseif side == 'top' then given.top
    else given.bottom
end

-- The position along a unit direction of the midpoint of one of the target's edges at a size.
function edgeAlong(anchor: Anchor, width: number, height: number, side: Side, direction: vector): number
  return vector.dot(edgePoint(sized(anchor, width, height), side), direction)
end

-- The reach of the nearest value, which it shares with the nearest value on the moved edge's other side along the same
-- direction.
function shared(list: { Candidate }, nearest: Near, point: vector): number
  local best = nearest.candidate
  local reach, spacing = best.reach, math.huge
  for _, candidate in list do
    if candidate.direction == best.direction then
      local gap = candidate.value - vector.dot(point, candidate.direction)
      local apart = math.abs(gap - nearest.gap)
      if gap * nearest.gap <= 0 and apart > SAME and apart < spacing then
        reach, spacing = shape.shared(best.reach, candidate.reach, apart), apart
      end
    end
  end
  return reach
end

-- The edges and centres of the other panels that a moved edge can meet: along the right of a parallel flat panel for a
-- side edge, and along the frame's up, or the up of a parallel flat panel that is not upright, for a top or bottom edge.
function candidates(
  target: Shape,
  others: { Shape },
  nearness: { number },
  horizontal: boolean,
  distance: number
): { Candidate }
  local list: { Candidate } = {}
  local function along(other: Shape, direction: vector, reach: number): ()
    local low, middle, high = shape.extent(other, direction)
    for _, value in { low, middle, high } do
      list[#list + 1] = { direction = direction, value = value, other = other.centre, reach = reach }
    end
  end
  for index, other in others do
    local reach = distance * nearness[index]
    local coplanar = position.coplanar(target, other)
    if horizontal then
      if coplanar then
        along(other, other.right, reach)
      end
    else
      along(other, shape.UP, reach)
      if coplanar and not shape.parallel(other.up, shape.UP) then
        along(other, other.up, reach)
      end
    end
  end
  return list
end

-- The dimension at which the moved edge meets the candidate's value from a proposed size, or nil where it does not move
-- along the candidate's direction or no positive size reaches the value.
function solve(
  anchor: Anchor,
  width: number,
  height: number,
  side: Side,
  horizontal: boolean,
  candidate: Candidate
): number?
  local direction, value = candidate.direction, candidate.value
  local function at(size: number): number
    local across, down = if horizontal then size else width, if horizontal then height else size
    return edgeAlong(anchor, across, down, side, direction) - value
  end
  local size = if horizontal then width else height
  for _ = 1, SECANTS do
    local miss = at(size)
    if math.abs(miss) < shape.HOLDS then
      return size
    end
    local slope = (at(size + STEP) - miss) / STEP
    if math.abs(slope) < 1e-6 then
      return nil
    end
    size -= miss / slope
    if size <= 0 then
      return nil
    end
  end
  return if math.abs(at(size)) < shape.HOLDS then size else nil
end

return table.freeze(resize)
