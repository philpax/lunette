-- The standard kinds' constructors, which the standard kinds provider publishes. Consumers obtain them through
-- `context:require` and pass them to the React-like library's mount, where `ui.useComponents` reads them.
-- Lengths that accept a token name, such as a gap of 'md', also accept metres.

local plugin = require '@lunette-plugin'
local schema = require '@lunette-plugin/schema'
local uiHost = require '@lunette-contracts/ui-host'
local vocabulary = require '@lunette-contracts/vocabulary'

local uiComponents = {}

export type Constructor = uiHost.Constructor

-- A surface checked only for being a table: the outlet's props type names the surface, which is too large a type for
-- a schema's inference.
local function surfaceOf(value: unknown): { [any]: any }
  if type(value) ~= 'table' then
    error('ui components: a Settings section edits a surface, not a ' .. type(value))
  end
  return value :: any
end

-- The sections that other plugins contribute to a panel's Settings popup, which the popup places beside its own
-- controls. `surface` is the surface of the panel that the popup edits: the panel itself, or the surface that an
-- attached panel, such as a window's titlebar, stands for.
uiComponents.settingsSections = uiHost.outlet {
  name = 'lunette/ui-components/settings-sections',
  version = { major = 1, minor = 0 },
  props = schema.object {
    surface = schema.custom<<{ [any]: any }>> { runtimeType = 'table', validate = surfaceOf },
  },
}

export type SettingsSectionProps = { read surface: vocabulary.Surface }

-- A choice among options, as a segmented control, a radio group, a dropdown, or tabs shows it.
export type Option = {
  read id: string,
  read label: string,
  read disabledReason: string?,
}

-- A named level on a slider; the slider snaps to it when released near it.
export type Detent = { read value: number, read label: string }

export type Column = { read id: string, read label: string, read width: number? }
export type TableRow = { read id: string, read cells: { read [number]: string } }

export type Service = {
  -- Structure.
  -- A panel face. Given a title, it shows the standard header band with detail, onBack, onClose, and the children of
  -- a HeaderActions child, and a trigger drag on the band's empty space moves the panel. While a menu provider runs,
  -- the band shows a menu control that opens the panel's context menu: `menuControl = false` omits it, and `menuOpen`
  -- with `onMenuOpenChange` lets a caller open it another way. `propertiesControl = false` omits the header's Settings
  -- control; `properties` supplies the controller that targets another panel, such as a native titlebar's target.
  read Panel: Constructor,
  read HeaderActions: Constructor,
  read Body: Constructor,
  read Section: Constructor,
  read Column: Constructor,
  read Row: Constructor,
  read Card: Constructor,
  read Separator: Constructor,
  read Spacer: Constructor,
  -- A region that scrolls vertically: its children, or `count` items from `renderItem(index)` of `rowHeight` metres,
  -- materialised only near the visible part. `bleed` reaches through the panel body's side padding.
  read ScrollView: Constructor,
  read Tabs: Constructor,
  -- A placement of an outlet: `outlet`, a declaration from `uiHost.outlet`, `props`, which every contribution receives,
  -- and `maxHeight`, the metres an attributed outlet gives each contribution before clipping it.
  read Outlet: Constructor,
  -- Display.
  read Text: Constructor,
  read Progress: Constructor,
  read Image: Constructor,
  -- Markdown: source, and onLink, which receives a link's target.
  read Markdown: Constructor,
  -- Actions.
  -- `icon` draws an image in the button's ink in place of its label, which stays the accessible name; `active`
  -- exposes the selected state and lifts the control.
  read Button: Constructor,
  read Chip: Constructor,
  -- Choices.
  read Toggle: Constructor,
  read Checkbox: Constructor,
  read RadioGroup: Constructor,
  read Segmented: Constructor,
  read Dropdown: Constructor,
  -- Values.
  -- `showHeading = false` omits the label row and detent names, for a slider whose heading sits beside a numeric
  -- entry; the label remains the accessible name.
  read Slider: Constructor,
  -- A signed angle in degrees on a 0 to 180 dial, with an optional snap angle the magnitude always rounds to. A centre
  -- button flips the sign unless `negatable = false`. `showHeading = false` omits the label row, for a control whose
  -- heading sits beside a numeric entry.
  read Angle: Constructor,
  -- Collections.
  read List: Constructor,
  read ListRow: Constructor,
  read Table: Constructor,
  -- Text input.
  read TextField: Constructor,
  -- Overlays: the content of dialog and follow panels.
  read Dialog: Constructor,
  read Toast: Constructor,
  -- Opens the Settings popup of the titled Panel that stands for the surface, which shows the contributed sections
  -- beside its own controls, and answers whether a Panel with a Settings control stands for it. A popup that is
  -- already open stays as it is.
  read openSettings: (Service, vocabulary.Surface) -> boolean,
}

export type Capability = plugin.Capability<Service>

uiComponents.capability = plugin.capability<<Service>> { name = 'lunette/ui-components', version = 2 }

return uiComponents
