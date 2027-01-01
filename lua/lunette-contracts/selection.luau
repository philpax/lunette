-- The selected members and the target that the precise tools act on. Selection starts no session and takes no focus.

local plugin = require '@lunette-plugin'
local inspection = require '@lunette-contracts/inspection'
local vocabulary = require '@lunette-contracts/vocabulary'

local selection = {}

export type Owner = plugin.Owner
export type Target = vocabulary.Target
export type Surface = vocabulary.Surface

-- Runs after the set changes.
export type Listener = { read run: () -> () }

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  -- The selected members in selection order. A target leaves when it closes or hides, or locks while in a group.
  read targets: (Service) -> { read [number]: Target },
  -- The single member or a rigid target over several members.
  read toolTarget: (Service) -> Target?,
  read selected: (Service, Target) -> boolean,
  -- Replaces the selection with the target, and answers whether the target is selected. A closed or hidden target is
  -- not selected, and the set does not change.
  read select: (Service, Target) -> boolean,
  -- Adds a member. An invalid addition leaves the selection unchanged.
  read add: (Service, Target) -> boolean,
  -- Removes a member and answers whether it was selected.
  read remove: (Service, Target) -> boolean,
  -- Replaces the set in one change, or leaves it unchanged if any member is ineligible.
  read replace: (Service, { read [number]: Target }) -> boolean,
  -- Empties the set, as the done action does.
  read clear: (Service) -> (),
  -- Resolves an eligible panel, including an owning panel a titlebar or frame stands for.
  read forSurface: (Service, Surface) -> Target?,
  -- Visible, movable, unlocked panels in enumeration order. Selection does not affect the result.
  read allTargets: (Service) -> { read [number]: Target },
  read selectAll: (Service) -> boolean,
  read toggle: (Service, Target) -> boolean,
  read toggleReason: (Service, Target) -> string?,
  -- Completes a mouse tap. Nil clears the selection unless the tap is additive.
  read click: (Service, Surface?, boolean) -> (),
  read mode: (Service) -> boolean,
  read setMode: (Service, boolean) -> (),
  read onModeChanged: (Service, Owner, Listener) -> plugin.Effect,
  read onChanged: (Service, Owner, Listener) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>

selection.capability = plugin.capability<<Service>> { name = 'lunette/selection', version = 3 }

return selection
