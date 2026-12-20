-- Bends a panel from its Settings popup through manipulation sessions on the panel's target, so a bend or an axis edit
-- enters the undo history, the transform lock refuses it, and a change of the workspace frame cancels a live one, as
-- every manipulation does. A dial drag proposes motion within one session that its release commits, and a typed value
-- proposes an exact state and commits at once. Closing the popup cancels a live drag, which restores the curvature at
-- its start. docs/development/ui/manipulation.md#inspector records the pattern.

local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local vocabulary = require '@lunette-contracts/vocabulary'

local bending = {}

type Surface = vocabulary.Surface
type Curvature = vocabulary.Curvature
type Control = interaction.SessionControl

export type Bending = {
  -- Why the surface cannot bend now, or nil when it can.
  read refusal: (Bending, Surface?) -> string?,
  -- Proposes a dial's curvature within the surface's live edit, which it begins where none is live. `ended` runs when
  -- something other than the popup cancels the edit, such as a frame change or a hidden panel.
  read preview: (Bending, Surface, Curvature, () -> ()) -> (),
  -- Proposes a curvature within the surface's edit and commits it: a dial's release as motion, and a typed value as an
  -- exact state. It answers false when no edit could begin, such as when another session holds the target.
  read commit: (Bending, Surface, Curvature, interaction.ProposalKind) -> boolean,
  -- Cancels the surface's live edit, which restores the curvature at its start.
  read cancel: (Bending, Surface?) -> (),
}

bending.NO_SERVICE = 'Bending a panel needs the interaction service.'
bending.UNSUPPORTED = 'This panel cannot bend.'
bending.LOCKED = 'The transform lock is on.'

-- `connection` answers the interaction service while one runs, with the owner that depends on it, which owns the edits.
function bending.new(connection: () -> plugin.Connection<interaction.Service>?): Bending
  -- The live edit of each surface. The interaction service allows one session per target, so one edit per surface.
  local edits: { [Surface]: Control } = setmetatable({}, { __mode = 'k' }) :: any
  local cancelling = false

  local function targetOf(surface: Surface?): (plugin.Connection<interaction.Service>?, interaction.Target?)
    local current = connection()
    if current == nil or surface == nil then
      return current, nil
    end
    return current, current.service:targetFor(surface)
  end

  local function live(surface: Surface): Control?
    local control = edits[surface]
    if control and control.session.live then
      return control
    end
    edits[surface] = nil
    return nil
  end

  local function edit(surface: Surface, ended: () -> ()): Control?
    local held = live(surface)
    if held then
      return held
    end
    local current, target = targetOf(surface)
    if current == nil or target == nil then
      return nil
    end
    local control = current.service:begin(current.owner, {
      target = target,
      onEnded = function(control: Control, ending: interaction.Ending): ()
        if edits[surface] == control then
          edits[surface] = nil
        end
        if ending.kind == 'cancel' and not cancelling then
          ended()
        end
      end,
    })
    if control then
      edits[surface] = control
    end
    return control
  end

  local function nothing(): () end

  return {
    refusal = function(_self: Bending, surface: Surface?): string?
      local current, target = targetOf(surface)
      if current == nil then
        return bending.NO_SERVICE
      elseif target == nil or not target.supports.curvature then
        return bending.UNSUPPORTED
      elseif target.transformLocked then
        return bending.LOCKED
      end
      return nil
    end,
    preview = function(_self: Bending, surface: Surface, curvature: Curvature, ended: () -> ()): ()
      local control = edit(surface, ended)
      if control then
        control:propose({ curvature = curvature }, 'motion')
      end
    end,
    commit = function(_self: Bending, surface: Surface, curvature: Curvature, kind: interaction.ProposalKind): boolean
      local control = edit(surface, nothing)
      if control == nil then
        return false
      end
      control:propose({ curvature = curvature }, kind)
      control:commit()
      return true
    end,
    cancel = function(_self: Bending, surface: Surface?): ()
      local control = if surface then live(surface) else nil
      if control then
        cancelling = true
        local ok, failure = pcall(control.cancel, control, 'user')
        cancelling = false
        if not ok then
          error(failure, 0)
        end
      end
    end,
  }
end

return bending
