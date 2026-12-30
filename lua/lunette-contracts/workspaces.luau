-- Workspace identity, membership, and activation, independent of tags and switcher layout.

local plugin = require '@lunette-plugin'
local vocabulary = require '@lunette-contracts/vocabulary'

local workspaces = {}

export type Id = string
export type Panel = vocabulary.Surface

export type Workspace = {
  read id: Id,
  read name: string?,
}

export type Memberships = { read [Id]: true }
export type Listener = { read run: () -> () }

export type Service = {
  -- The order of a listing carries no meaning.
  read list: (Service) -> { Workspace },
  read active: (Service) -> Workspace,
  read activate: (Service, Id) -> (boolean, string?),
  read create: (Service) -> Workspace,
  read rename: (Service, Id, string) -> (boolean, string?),
  read delete: (Service, Id) -> (boolean, string?),
  read members: (Service, Id) -> { Panel },
  read memberships: (Service, Panel) -> Memberships,
  read isPinned: (Service, Panel) -> boolean,
  read assign: (Service, Panel, Id?) -> (boolean, string?),
  read pin: (Service, Panel) -> (boolean, string?),
  read unpin: (Service, Panel) -> (boolean, string?),
  -- Holds an existing workspace against automatic removal, not explicit deletion, for the owner's lifetime.
  read hold: (Service, plugin.Owner, Id) -> plugin.Effect,
  read onChanged: (Service, plugin.Owner, Listener) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>
workspaces.capability = plugin.capability<<Service>> { name = 'lunette/workspaces', version = 1 }

return workspaces
