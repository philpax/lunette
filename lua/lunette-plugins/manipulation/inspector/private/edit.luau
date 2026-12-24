-- The session behind one Transform section's edits of its target. A preview proposes within a session that stays live
-- until a commit or a revert, and a commit without a preview begins a session and commits it at once, so each
-- committed edit is one session and one history entry. Every proposal is exact, so registered assists leave it
-- unchanged.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'

local edit = {}

type Target = interaction.Target
type TargetState = interaction.TargetState
type Control = interaction.SessionControl

export type Edit = {
  -- The target's state when the live preview began, or nil without one.
  read start: (Edit) -> TargetState?,
  -- Each answers whether the session took the proposal: the interaction service refuses a session on a target that is
  -- dead, hidden, transform-locked, or in another live session.
  read preview: (Edit, TargetState) -> boolean,
  read commit: (Edit, TargetState) -> boolean,
  -- Cancels the live preview, which restores what it changed.
  read revert: (Edit) -> (),
}

function edit.new(service: interaction.Service, owner: plugin.Owner, target: Target): Edit
  local control: Control? = nil

  local function live(): Control?
    local current = control
    if current and current.session.live then
      return current
    end
    control = nil
    return nil
  end

  local function session(): Control?
    local current = live()
    if current then
      return current
    end
    control = service:begin(owner, { target = target })
    return control
  end

  return {
    start = function(_self: Edit): TargetState?
      local current = live()
      return if current then current.session.start else nil
    end,
    preview = function(_self: Edit, proposal: TargetState): boolean
      local current = session()
      if current == nil then
        return false
      end
      current:propose(proposal, 'exact')
      return true
    end,
    commit = function(_self: Edit, proposal: TargetState): boolean
      local current = session()
      if current == nil then
        return false
      end
      current:propose(proposal, 'exact')
      return current:commit()
    end,
    revert = function(_self: Edit): ()
      local current = live()
      if current then
        current:cancel 'user'
      end
    end,
  }
end

return edit
