-- The set of targets that the precise tools act on. A consumer iterates the set rather than assume a single member, so
-- a provider that holds more than one target changes no consumer. Selection starts no session and takes no keyboard
-- focus.

local plugin = require '@lunette-plugin'
local inspection = require '@lunette-contracts/inspection'
local vocabulary = require '@lunette-contracts/vocabulary'

local selection = {}

export type Owner = plugin.Owner
export type Target = vocabulary.Target

-- Runs after the set changes.
export type Listener = { read run: () -> () }

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  -- The selected targets, oldest first. A target leaves the set when it closes or is hidden.
  read targets: (Service) -> { read [number]: Target },
  read selected: (Service, Target) -> boolean,
  -- Replaces the selection with the target, and answers whether the target is selected. A closed or hidden target is
  -- not selected, and the set does not change.
  read select: (Service, Target) -> boolean,
  -- Empties the set, as the done action does.
  read clear: (Service) -> (),
  read onChanged: (Service, Owner, Listener) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>

selection.capability = plugin.capability<<Service>> { name = 'lunette/selection', version = 1 }

return selection
