-- Announces the windows that the arrangement recognises after their application opens them again. A window is often
-- recognised only once its application sets its title, which is after the window opened.

local plugin = require '@lunette-plugin'
local panels = require '@lunette-contracts/panels'

local returningWindows = {}

-- A window panel whose `PanelId` changed, because it was recognised or because a recognised window took its slot.
export type Change = {
  read panel: panels.Panel,
  read recognised: boolean,
  -- The `vocabulary.WORKSPACE_PROPERTY` that a recognised window had when it was last open.
  read workspace: string?,
}

export type Listener = { read run: (Change) -> () }

export type Service = {
  -- Runs after the panel took its saved pose, size, tags, and properties.
  read onChanged: (Service, plugin.Owner, Listener) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>
returningWindows.capability = plugin.capability<<Service>> { name = 'lunette/returning-windows', version = 1 }

return returningWindows
