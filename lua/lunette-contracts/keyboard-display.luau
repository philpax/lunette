-- Owns one session keyboard's visibility. Local focus can request it without making it manually visible.
local plugin = require '@lunette-plugin'
local inspection = require '@lunette-contracts/inspection'

local display = {}

export type Owner = plugin.Owner
-- `user-hide` is a hide the user asked for on the keyboard itself.
export type Reason = 'show' | 'hide' | 'user-hide' | 'destroy'
export type Change = { read visible: boolean, read reason: Reason }
export type Listener = { read run: (Change) -> () }
export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  read show: (Service) -> boolean,
  read hide: (Service) -> boolean,
  read toggle: (Service) -> boolean,
  read isVisible: (Service) -> boolean,
  -- Keeps the keyboard out of sight and out of reach while the effect holds, without changing its visibility, focus
  -- intent, or placement, so it returns where it was.
  read suppress: (Service, Owner) -> plugin.Effect,
  read onChanged: (Service, Owner, Listener) -> plugin.Effect,
}
export type Capability = plugin.Capability<Service>

display.capability = plugin.capability<<Service>> { name = 'lunette/keyboard-display', version = 1 }

return display
