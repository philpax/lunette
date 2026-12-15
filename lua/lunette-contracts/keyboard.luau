-- The keyboard service contract. Key geometry is data here because a configuration writes rows for whichever
-- provider serves it.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'

local keyboard = {}

export type Owner = plugin.Owner

-- The layer `base` names the rows. A `custom` action does nothing unless an override of the provider's key kind
-- handles it.
export type Action =
  { read kind: 'hide' }
  | { read kind: 'layer', read layer: string }
  | { read kind: 'text', read text: string }
  | { read kind: 'chord', read code: number, read modifiers: { read [number]: lunette.ModifierName } }
  | { read kind: 'custom', read name: string }

-- A key with neither `code` nor `action` is a spacer. Sizes and the `x` gap are in key units. `label` replaces the
-- keymap's legend.
export type Key = {
  read code: number?,
  read action: Action?,
  read label: string?,
  read width: number?,
  read height: number?,
  read x: number?,
}

-- A row advances by its shortest key's height, so a taller key reaches into the row below. An empty row advances by
-- one unit.
export type KeyRow = { read [number]: Key }

export type Options = {
  -- The panel's name, which placement memory and the properties store remember it by.
  read name: string?,
  -- Runs when the user asks to hide the keyboard, by a hide key or the Close button. The owner decides whether to.
  read onHide: (() -> ())?,
}

-- A keyboard is a UI host panel, which the host offers and draws. Its owner places and shows it. It starts hidden.
export type Keyboard = {
  read dead: boolean,
  read visible: boolean,
  read panel: uiHost.Panel,
  -- Hiding the keyboard also releases its modifiers.
  read setVisible: (Keyboard, boolean) -> (),
  read destroy: (Keyboard) -> boolean,
}

local inspection = require '@lunette-contracts/inspection'

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  read new: (Service, Owner, Options?) -> Keyboard,
}

export type Capability = plugin.Capability<Service>

local capability = plugin.capability<<Service>> { name = 'lunette/keyboard', version = 6 }

keyboard.capability = capability

return keyboard
