-- What the switcher's sessions act on. The cursor is no panel, so a target has no state for a session to change, to
-- restore, or to record, and no surface that a drop could name.
local interaction = require '@lunette-contracts/interaction'

local target = {}

type Target = interaction.Target
type TargetState = interaction.TargetState

function target.new(): Target
  return table.freeze {
    dead = false,
    hidden = false,
    transformLocked = false,
    supports = {},
    resizing = false,
    state = function(_self: Target): TargetState
      return {}
    end,
    limit = function(_self: Target, _proposal: TargetState): TargetState
      return {}
    end,
    apply = function(_self: Target, _state: TargetState): () end,
  }
end

return target
