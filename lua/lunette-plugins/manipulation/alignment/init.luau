-- Alignment geometry for manipulation assists. It finds the alignments of a proposed pose with nearby panels and with
-- the workspace frame, and the guide that shows each: edges and centres, coplanarity, equal spacing, and level and
-- facing orientations. It also aligns the edges that a resize moves with the edges and centres of nearby panels. An
-- alignment pulls the target more weakly towards the end of its reach, so a target that moves slowly through one never
-- jumps. Every pose, position, and direction is in the workspace frame, where up is +Y, and every function answers
-- values that the caller owns. The library reads no device, keeps no state, and acquires no resources; a caller that
-- snaps many proposals among panels that stay where they are keeps their scene.
-- docs/development/ui/manipulation.md#snapping specifies the snaps.
local facing = require '@lunette-plugins/manipulation/facing'
local shape = require '@self/private/shape'
local gaps = require '@self/private/gaps'
local alignments = require '@self/private/alignments'
local orientation = require '@self/private/orientation'
local position = require '@self/private/position'
local spacing = require '@self/private/spacing'
local resize = require '@self/private/resize'

local alignment = {}

export type Panel = shape.Panel
export type Subspace = shape.Subspace
export type Tuning = shape.Tuning
export type View = shape.View
export type GuideKind = shape.GuideKind
export type Guide = shape.Guide
export type Edges = resize.Edges
export type Resized = resize.Resized

-- The snapped pose, which keeps the given pose's scale, and a guide for each alignment that holds at it.
export type Snapped = {
  read pose: Mat4,
  read guides: { Guide },
}

-- The geometry of other panels that snaps among them share: their shapes, and the gaps between neighbours that equal
-- spacing repeats. A scene holds values and no panel, so a panel that moves after its scene is built keeps its old
-- place in that scene.
export type Scene = {
  read shapes: { shape.Shape },
  read gaps: gaps.Gaps,
}

alignment.UP = shape.UP

type Shape = shape.Shape
type Alignment = alignments.Alignment

-- Alignments along one normal that lie within this many metres of each other are one.
local SAME = 1e-3

-- The private implementation below the public functions.
local neighbours: (Shape, Scene, Tuning) -> ({ Shape }, { number })
local collect: ({ Alignment }, Shape, { Shape }, { number }, Scene, number, number?) -> ()
local rival: ({ Alignment }, Alignment) -> Alignment?
local distinct: ({ Guide }) -> { Guide }

-- The scene of the other panels. Building it takes time quadratic in their number, so a caller that snaps many
-- proposals among the same panels builds it once.
function alignment.scene(others: { read [number]: Panel }): Scene
  local shapes: { Shape } = {}
  for _, other in others do
    shapes[#shapes + 1] = shape.of(other, other.pose)
  end
  return table.freeze { shapes = shapes, gaps = gaps.of(shapes) }
end

-- Snaps a proposed pose of the target to the nearby panels and to the workspace frame, within the subspace. The
-- orientation snaps first, about the panel's centre, and then the position, one alignment at a time, shortest move
-- first, each keeping those before it. Every alignment that holds at the result has a guide, whether this proposal
-- snapped to it or reached it on its own.
function alignment.snap(
  target: Panel,
  others: { read [number]: Panel },
  view: View,
  subspace: Subspace,
  tuning: Tuning
): Snapped
  return alignment.snapIn(target, alignment.scene(others), view, subspace, tuning)
end

-- Snaps a proposed pose of the target as `snap` does, to the other panels of a scene.
function alignment.snapIn(target: Panel, scene: Scene, view: View, subspace: Subspace, tuning: Tuning): Snapped
  local proposed = shape.of(target, target.pose)
  local others, nearness = neighbours(proposed, scene, tuning)
  local turned = orientation.snap(target, proposed, others, nearness, view, subspace, tuning)
  local current = if turned == nil
    then proposed
    else shape.of(target, shape.posed(facing.position(target.pose), turned))
  local found: { Alignment } = {}
  local basis = table.clone(subspace.translation) :: { vector }
  while #basis > 0 do
    local best: Alignment?, along, shortest = nil, vector.zero, math.huge
    table.clear(found)
    -- An alignment just out of reach still shares the space between it and one within reach, so the search looks
    -- twice as far as a pull.
    collect(found, current, others, nearness, scene, 2 * tuning.distance, tuning.distance)
    for _, candidate in found do
      local move = if math.abs(candidate.offset) <= candidate.reach
        then facing.within(basis, candidate.normal, candidate.offset)
        else nil
      if move then
        local length = vector.magnitude(move)
        if
          length <= candidate.reach
          and length < shortest
          and math.abs(alignments.residual(candidate, current.centre + move)) < shape.HOLDS
        then
          best, along, shortest = candidate, move, length
        end
      end
    end
    if not best then
      break
    end
    local other = rival(found, best)
    local reach = best.reach
    if other then
      reach = shape.shared(reach, other.reach, math.abs(best.offset) + math.abs(other.offset))
    end
    if shortest > 0 then
      shape.move(current, along * (shape.pull(shortest, reach, tuning.hold) / shortest))
    end
    basis = facing.without(basis, best.normal)
  end
  local guides = orientation.guides(current, others, view)
  table.clear(found)
  collect(found, current, others, nearness, scene, shape.HOLDS)
  for _, candidate in found do
    if math.abs(alignments.residual(candidate, current.centre)) < shape.HOLDS then
      alignments.guides(candidate, current, guides)
    end
  end
  return {
    pose = facing.place(current.centre, turned or facing.orientation(target.pose), facing.scale(target.pose)),
    guides = distinct(guides),
  }
end

-- Snaps a resize of the target from the place and size that it starts at to a proposed width and height in metres. Each
-- edge that `edges` names meets an edge or the centre of a nearby panel of the scene, within the tuning's distance, while
-- the opposite edge stays in place, and the guide of each alignment that holds is answered.
function alignment.resize(
  target: Panel,
  width: number,
  height: number,
  scene: Scene,
  edges: Edges,
  tuning: Tuning
): Resized
  local others, nearness = neighbours(resize.shape(target, width, height, edges), scene, tuning)
  return resize.snap(target, width, height, others, nearness, edges, tuning)
end

-- The panels near the target, and how near each is, from one for a panel beside it to zero.
function neighbours(target: Shape, scene: Scene, tuning: Tuning): ({ Shape }, { number })
  local others: { Shape } = {}
  local nearness: { number } = {}
  for _, other in scene.shapes do
    local near = shape.nearness(target, other, tuning.near)
    if near > 0 then
      others[#others + 1] = other
      nearness[#nearness + 1] = near
    end
  end
  return others, nearness
end

-- Adds every position alignment of the target whose offset lies within the limit. Each pulls from the full reach
-- scaled by how near its panel is.
function collect(
  list: { Alignment },
  target: Shape,
  others: { Shape },
  nearness: { number },
  scene: Scene,
  limit: number,
  full: number?
): ()
  local most = full or limit
  for index, other in others do
    local reach = most * nearness[index]
    position.against(list, target, other, limit, reach)
    spacing.against(list, target, other, scene.gaps, limit, reach)
  end
  spacing.between(list, target, others, nearness, limit, most)
end

-- The nearest alignment on the other side of the target from the given one, along the same normal, or nil. One that
-- differs from it by less than a millimetre is the same alignment met by another panel.
function rival(found: { Alignment }, best: Alignment): Alignment?
  local nearest: Alignment?, distance = nil, math.huge
  for _, candidate in found do
    local facingWay = vector.dot(candidate.normal, best.normal)
    if math.abs(facingWay) > 0.999 then
      local offset = candidate.offset * math.sign(facingWay)
      if offset * best.offset <= 0 and math.abs(offset - best.offset) > SAME and math.abs(offset) < distance then
        nearest, distance = candidate, math.abs(offset)
      end
    end
  end
  return nearest
end

-- The guides without repeats of one segment of one kind.
function distinct(guides: { Guide }): { Guide }
  local result: { Guide } = {}
  for _, guide in guides do
    local repeated = false
    for _, kept in result do
      if
        kept.kind == guide.kind
        and vector.magnitude(kept.from - guide.from) < shape.HOLDS
        and vector.magnitude(kept.to - guide.to) < shape.HOLDS
      then
        repeated = true
        break
      end
    end
    if not repeated then
      result[#result + 1] = guide
    end
  end
  return result
end

return table.freeze(alignment)
