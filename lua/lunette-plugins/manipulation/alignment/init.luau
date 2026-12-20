-- Alignment geometry for manipulation assists. It finds the alignments of a proposed pose with other panels and with
-- the workspace frame, and the guide that shows each: edges and centres, coplanarity, equal spacing, and level and
-- facing orientations. Every pose, position, and direction is in the workspace frame, where up is +Y, and every
-- function answers values that the caller owns. The library reads no device, caches nothing, and acquires no
-- resources. docs/development/ui/manipulation.md#snapping specifies the snaps.
local facing = require '@lunette-plugins/manipulation/facing'
local shape = require '@self/private/shape'
local orientation = require '@self/private/orientation'
local position = require '@self/private/position'
local spacing = require '@self/private/spacing'

local alignment = {}

export type Panel = shape.Panel
export type Subspace = shape.Subspace
export type Tuning = shape.Tuning
export type View = shape.View
export type GuideKind = shape.GuideKind
export type Guide = shape.Guide

-- The snapped pose, which keeps the given pose's scale, and a guide for each alignment that holds at it.
export type Snapped = {
  read pose: Mat4,
  read guides: { Guide },
}

alignment.UP = shape.UP

type Shape = shape.Shape

-- The private implementation below the public functions.
local alignments: (Shape, { Shape }, spacing.Gaps, number) -> { position.Alignment }
local distinct: ({ Guide }) -> { Guide }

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
  local shapes: { Shape } = {}
  for _, other in others do
    shapes[#shapes + 1] = shape.of(other, other.pose)
  end
  local turned = orientation.snap(target, shapes, view, subspace, tuning)
  local centre = facing.position(target.pose)
  local gaps = spacing.gaps(shapes)
  local basis = table.clone(subspace.translation) :: { vector }
  while #basis > 0 do
    local current = shape.of(target, shape.posed(centre, turned))
    local best: { move: vector, normal: vector }? = nil
    local shortest = tuning.distance
    for _, found in alignments(current, shapes, gaps, tuning.distance) do
      local move = facing.within(basis, found.normal, found.offset)
      if move then
        local length = vector.magnitude(move)
        if length <= shortest and math.abs(found.residual(centre + move)) < shape.HOLDS then
          best, shortest = { move = move, normal = found.normal }, length
        end
      end
    end
    if not best then
      break
    end
    centre += best.move
    basis = facing.without(basis, best.normal)
  end
  local final = shape.of(target, shape.posed(centre, turned))
  local guides = orientation.guides(final, shapes, view)
  for _, found in alignments(final, shapes, gaps, shape.HOLDS) do
    if math.abs(found.residual(centre)) < shape.HOLDS then
      for _, guide in found.guides(final) do
        guides[#guides + 1] = guide
      end
    end
  end
  return {
    pose = facing.place(centre, turned, facing.scale(target.pose)),
    guides = distinct(guides),
  }
end

-- Every position alignment of the target whose move lies within the limit.
function alignments(target: Shape, others: { Shape }, gaps: spacing.Gaps, limit: number): { position.Alignment }
  local list: { position.Alignment } = {}
  for _, other in others do
    position.against(list, target, other, limit)
    spacing.against(list, target, other, gaps, limit)
  end
  spacing.between(list, target, others, limit)
  return list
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
