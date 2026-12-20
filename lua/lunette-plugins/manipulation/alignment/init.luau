-- Alignment geometry for manipulation assists. It finds the alignments of a proposed pose with other panels and with
-- the workspace frame, and the guide that shows each: edges and centres, coplanarity, equal spacing, and level and
-- facing orientations. It also aligns the edges that a resize moves with the edges and centres of other panels. Every pose, position, and direction is in the workspace frame, where up is +Y, and every
-- function answers values that the caller owns. The library reads no device, keeps no state, and acquires no
-- resources; a caller that snaps many proposals among panels that stay where they are keeps their scene.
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

-- The geometry of other panels that snaps among them share: their shapes, and the gaps of their rows and columns
-- sorted by length. A scene holds values and no panel, so a panel that moves after its scene is built keeps its old
-- place in that scene.
export type Scene = {
  read shapes: { shape.Shape },
  read gaps: gaps.Gaps,
}

alignment.UP = shape.UP

type Shape = shape.Shape
type Alignment = alignments.Alignment

-- The private implementation below the public functions.
local collect: ({ Alignment }, Shape, Scene, number) -> ()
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

-- Snaps a proposed pose of the target to the other panels and to the workspace frame, within the subspace. The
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
  local shapes = scene.shapes
  local turned = orientation.snap(target, shapes, view, subspace, tuning)
  local centre = facing.position(target.pose)
  local found: { Alignment } = {}
  local basis = table.clone(subspace.translation) :: { vector }
  while #basis > 0 do
    local current = shape.of(target, shape.posed(centre, turned))
    local best: vector?, normal, shortest = nil, vector.zero, tuning.distance
    table.clear(found)
    collect(found, current, scene, tuning.distance)
    for _, candidate in found do
      local move = facing.within(basis, candidate.normal, candidate.offset)
      if move then
        local length = vector.magnitude(move)
        if length <= shortest and math.abs(alignments.residual(candidate, centre + move)) < shape.HOLDS then
          best, normal, shortest = move, candidate.normal, length
        end
      end
    end
    if not best then
      break
    end
    centre += best
    basis = facing.without(basis, normal)
  end
  local final = shape.of(target, shape.posed(centre, turned))
  local guides = orientation.guides(final, shapes, view)
  table.clear(found)
  collect(found, final, scene, shape.HOLDS)
  for _, candidate in found do
    if math.abs(alignments.residual(candidate, centre)) < shape.HOLDS then
      alignments.guides(candidate, final, guides)
    end
  end
  return {
    pose = facing.place(centre, turned, facing.scale(target.pose)),
    guides = distinct(guides),
  }
end

-- Snaps a resize that keeps the target's centre: each edge that `edges` names meets an edge or the centre of another
-- panel of the scene, within the tuning's distance, and the guide of each alignment that holds is answered. The
-- target's width and height are the proposed size in metres, and its pose stays as it is.
function alignment.resize(target: Panel, scene: Scene, edges: Edges, tuning: Tuning): Resized
  return resize.snap(target, scene.shapes, edges, tuning.distance)
end

-- Adds every position alignment of the target whose move lies within the limit.
function collect(list: { Alignment }, target: Shape, scene: Scene, limit: number): ()
  for _, other in scene.shapes do
    position.against(list, target, other, limit)
    spacing.against(list, target, other, scene.gaps, limit)
  end
  spacing.between(list, target, scene.shapes, scene.gaps, limit)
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
