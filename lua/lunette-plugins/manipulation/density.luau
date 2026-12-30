-- Density as an operation on a target's state: a panel keeps its width in metres while its content size grows or shrinks,
-- so more or less content fits in the same place. A density is the content units in a metre of the panel's width.
local vocabulary = require '@lunette-contracts/vocabulary'

local density = {}

type TargetState = vocabulary.TargetState
type ContentLimits = vocabulary.ContentLimits

-- The density of a state, or nil without a content size or a width.
function density.of(state: TargetState): number?
  local size, scale = state.contentSize, state.scale
  if size == nil or scale == nil or not (scale > 0) then
    return nil
  end
  return size.width / scale
end

-- The proposal that multiplies a state's density and keeps its width and its proportions, or nil for a state that has no
-- density. The limits hold the factor rather than each dimension, so a panel that reaches one keeps its proportions.
function density.scaled(state: TargetState, factor: number, limits: ContentLimits?): TargetState?
  local size, scale = state.contentSize, state.scale
  if size == nil or scale == nil or not (scale > 0) then
    return nil
  end
  local held = factor
  if limits then
    held = math.min(held, limits.maxWidth / size.width, limits.maxHeight / size.height)
    held = math.max(held, limits.minWidth / size.width, limits.minHeight / size.height)
  end
  return { scale = scale, contentSize = { width = size.width * held, height = size.height * held } }
end

return density
