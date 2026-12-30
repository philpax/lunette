-- Menu actions belong to registering owners; rendering and action policy belong to consumers.

local plugin = require '@lunette-plugin'
local inspection = require '@lunette-contracts/inspection'
local vocabulary = require '@lunette-contracts/vocabulary'

local menu = {}

-- The group at the top of the menu, for what a user reaches for most. The menu shows it without a heading.
menu.TOP = 'Main'

-- The groups that the menu shows first, in this order. Any other group follows, in alphabetical order.
menu.GROUPS = table.freeze {
  menu.TOP,
  'View',
  'History',
  'Monitors',
  'Windows',
  'Workspaces',
  'Appearance',
  'System',
} :: { read [number]: string }

export type Owner = plugin.Owner

export type Action = {
  read id: string,
  read label: string,
  read group: string?,
  -- Where the action stands in its group, the lowest first. Actions without an order follow, by label.
  read order: number?,
  -- An SVG document a renderer may draw in place of the label where space is short. The label still names the action.
  read icon: string?,
  read enabled: boolean?,
  -- A reason disables the action independently of enabled.
  read disabledReason: string?,
  read selected: boolean?,
  -- An action has `run` or `submenu`, never both.
  read run: (() -> ())?,
  -- Answers the items of the action's submenu each time it opens.
  read submenu: (() -> { read [number]: Item })?,
}

-- One choice in an action's submenu. Items without a group come last.
export type Item = {
  read id: string,
  read label: string,
  read group: string?,
  -- Where the item stands in its group, the lowest first. Items without an order follow, by label.
  read order: number?,
  -- A short status shown beside the label, separate from the text used to filter the item.
  read trailing: string?,
  read run: (Origin) -> (),
}

-- The menu that an item was chosen from: its pose in the workspace frame, copied, and a function that closes it.
export type Origin = {
  read pose: Mat4,
  read close: () -> (),
}

-- Omitted state fields preserve their current values.
export type State = {
  read enabled: boolean?,
  -- A string sets the reason, false clears it, and omission preserves it.
  read disabledReason: (string | false)?,
  read selected: boolean?,
  -- A toggle can show its state by swapping its icon. An action registered without an icon can gain one.
  read icon: string?,
}

-- A registration the owner keeps to change its action's state. `update` returns false once the action is gone.
export type Registration = {
  read update: (Registration, State) -> boolean,
  read dispose: (Registration) -> (),
}

-- Identity is by reference, not by the fields of this callback-free token.
export type Token = {
  read kind: 'menu-token',
}

export type Descriptor = {
  read id: string,
  read label: string,
  read group: string,
  read order: number?,
  read icon: string?,
  read enabled: boolean,
  read disabledReason: string?,
  read selected: boolean,
  -- Whether choosing the action opens a submenu, whose items `listItems` answers, instead of invoking it.
  read submenu: boolean,
  read token: Token,
}

-- A submenu item as `listItems` answers it. Its token names the item for `invokeItem`.
export type ItemDescriptor = {
  read id: string,
  read label: string,
  read group: string,
  read order: number?,
  read trailing: string?,
  read token: Token,
}

-- An action that a panel's context menu offers for the panel it opens on. Panel actions have their own id namespace, so
-- a global action and a panel action can share an id, as Undo does.
export type PanelAction = {
  read id: string,
  read label: string,
  read group: string?,
  read icon: string?,
  -- Whether the action appears for the surface. Omission offers it for every surface, and a raised error hides it.
  read offers: ((vocabulary.Surface) -> boolean)?,
  -- A reason disables the action for the surface, and nil leaves it enabled. A raised error disables it.
  read disabledReason: ((vocabulary.Surface) -> string?)?,
  -- A short status beside the action label. A raised error omits the status.
  read trailing: ((vocabulary.Surface) -> string?)?,
  -- Runs on the surface that the menu opened for.
  read run: (vocabulary.Surface) -> (),
}

-- The row of a panel action for one surface. A registration's `update` sets `enabled`, `disabledReason`, and `icon` for
-- every surface and rejects `selected`, which panel actions do not have. A reason from the registration precedes the
-- action's reason for the surface.
export type PanelDescriptor = {
  read id: string,
  read label: string,
  read group: string,
  read icon: string?,
  read enabled: boolean,
  read disabledReason: string?,
  read trailing: string?,
  read token: Token,
}

export type Result =
  { read kind: 'invoked' }
  | { read kind: 'unavailable' }
  | { read kind: 'failed', read message: string }

-- Runs after an action, global or panel, is registered, updated, or removed.
export type Listener = { read run: () -> () }

export type Service = {
  read register: (Service, Owner, Action) -> Registration,
  read list: (Service) -> { read [number]: Descriptor },
  -- An expected token prevents a stale row from invoking a replacement with the same id.
  read invoke: (Service, string, Token?) -> Result,
  -- Builds the submenu of an action now. It is empty for an action that is unavailable or has no submenu, and for a
  -- submenu that raises or answers an invalid item.
  read listItems: (Service, string, Token?) -> { read [number]: ItemDescriptor },
  -- Answers `unavailable` once the item's action is gone or disabled.
  read invokeItem: (Service, ItemDescriptor, Origin) -> Result,
  read registerPanelAction: (Service, Owner, PanelAction) -> Registration,
  -- The actions offered for the surface, sorted like `list`. A dead surface has none.
  read listPanel: (Service, vocabulary.Surface) -> { read [number]: PanelDescriptor },
  -- Answers `unavailable` for a dead surface, an action that does not offer itself for the surface, and a disabled one.
  read invokePanel: (Service, string, vocabulary.Surface, Token?) -> Result,
  read onChanged: (Service, Owner, Listener) -> plugin.Effect,
  read inspect: (Service) -> inspection.Snapshot,
}

export type Capability = plugin.Capability<Service>

menu.capability = plugin.capability<<Service>> { name = 'lunette/menu', version = 6 }

return menu
