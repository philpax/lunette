-- Validates plain menu inputs and captures values before an owner acquires a registration.

local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/menu'
local vocabulary = require '@lunette-contracts/vocabulary'

local snapshot = {}

export type Metadata = {
  read id: string,
  read label: string,
  read group: string,
  read order: number?,
  read icon: string?,
  read enabled: boolean,
  read disabledReason: string?,
  read selected: boolean,
}

-- The callbacks of a panel action. Each runs under a protected call with the surface the menu opened for.
export type PanelCallbacks = {
  read offers: ((vocabulary.Surface) -> boolean)?,
  read disabledReason: ((vocabulary.Surface) -> string?)?,
  read trailing: ((vocabulary.Surface) -> string?)?,
  read run: (vocabulary.Surface) -> (),
}

export type Item = {
  read id: string,
  read label: string,
  read group: string,
  read order: number?,
  read trailing: string?,
  read run: (contract.Origin) -> (),
}

type Raw = { [unknown]: unknown }

local ACTION_KEYS: { string } =
  { 'id', 'label', 'group', 'order', 'icon', 'enabled', 'disabledReason', 'selected', 'run', 'submenu' }
local ITEM_KEYS: { string } = { 'id', 'label', 'group', 'order', 'trailing', 'run' }
local PANEL_ACTION_KEYS: { string } = { 'id', 'label', 'group', 'icon', 'offers', 'disabledReason', 'trailing', 'run' }
local STATE_KEYS: { string } = { 'enabled', 'disabledReason', 'selected', 'icon' }
-- A panel action has no selected state, so an update that sets one is a mistake rather than a no-op.
local PANEL_STATE_KEYS: { string } = { 'enabled', 'disabledReason', 'icon' }

local function plain(operation: string, field: string, value: unknown): Raw
  if type(value) ~= 'table' then
    error('menu ' .. operation .. ': ' .. field .. ' is a plain table, not a ' .. type(value), 3)
  end
  return value :: Raw
end

function snapshot.id(operation: string, value: unknown): string
  if type(value) ~= 'string' or value == '' then
    error('menu ' .. operation .. ': id is a non-empty string, not ' .. tostring(value), 3)
  end
  return value :: string
end

local function flag(operation: string, field: string, value: unknown): boolean?
  if value ~= nil and type(value) ~= 'boolean' then
    error('menu ' .. operation .. ': ' .. field .. ' is a boolean, not a ' .. type(value), 3)
  end
  return value :: boolean?
end

local function svg(operation: string, value: unknown): string?
  if value ~= nil and (type(value) ~= 'string' or value == '') then
    error('menu ' .. operation .. ': icon is a non-empty SVG document, not ' .. tostring(value), 4)
  end
  return value :: string?
end

local function reason(operation: string, value: unknown): string?
  if value ~= nil and (type(value) ~= 'string' or value == '') then
    error('menu ' .. operation .. ': disabledReason is a non-empty string, not ' .. tostring(value), 4)
  end
  return value :: string?
end

local function label(operation: string, value: unknown): string
  if type(value) ~= 'string' or value == '' then
    error('menu ' .. operation .. ': label is a non-empty string, not ' .. tostring(value), 4)
  end
  return value :: string
end

local function group(operation: string, value: unknown): string
  if value ~= nil and type(value) ~= 'string' then
    error('menu ' .. operation .. ': group is a string, not a ' .. type(value), 4)
  end
  return (value :: string?) or ''
end

local function order(operation: string, value: unknown): number?
  if value ~= nil and (type(value) ~= 'number' or value ~= value) then
    error('menu ' .. operation .. ': order is a number, not ' .. tostring(value), 4)
  end
  return value :: number?
end

local function callback(operation: string, field: string, value: unknown, optional: boolean): unknown
  if type(value) ~= 'function' and not (optional and value == nil) then
    error('menu ' .. operation .. ': ' .. field .. ' is a function, not a ' .. type(value), 4)
  end
  return value
end

local function state(raw: Raw): contract.State
  return {
    enabled = flag('update', 'enabled', raw.enabled),
    disabledReason = if raw.disabledReason == false then false else reason('update', raw.disabledReason),
    selected = flag('update', 'selected', raw.selected),
    icon = svg('update', raw.icon),
  }
end

-- The items a submenu answered, checked and copied, each with its callback.
function snapshot.items(value: unknown): { Item }
  local raw = plain('listItems', 'the submenu', value)
  local result: { Item } = {}
  local seen: { [string]: true } = {}
  for index, entry in ipairs(raw :: any) do
    local item = plain('listItems', `item {index}`, entry)
    plugin.rejectUnknownFields('menu listItems', item, ITEM_KEYS, 2)
    local id = snapshot.id('listItems', item.id)
    if seen[id] then
      error('menu listItems: ' .. id .. ' is listed twice', 2)
    end
    seen[id] = true
    result[#result + 1] = {
      id = id,
      label = label('listItems', item.label),
      group = group('listItems', item.group),
      order = order('listItems', item.order),
      trailing = if item.trailing == nil then nil else label('listItems', item.trailing),
      run = callback('listItems', 'run', item.run, false) :: (contract.Origin) -> (),
    }
  end
  local count = 0
  for _ in raw do
    count += 1
  end
  if count ~= #result then
    error('menu listItems: the submenu is a list of items', 2)
  end
  return result
end

-- The callback of a global action is `run`, or `submenu` in its place.
function snapshot.action(value: unknown): (Metadata, (() -> ())?, (() -> unknown)?)
  local raw = plain('register', 'action', value)
  plugin.rejectUnknownFields('menu register', raw, ACTION_KEYS, 2)
  local id = snapshot.id('register', raw.id)
  local checkedLabel = label('register', raw.label)
  local checkedGroup = group('register', raw.group)
  local checkedOrder = order('register', raw.order)
  local icon = svg('register', raw.icon)
  local enabled = flag('register', 'enabled', raw.enabled)
  local selected = flag('register', 'selected', raw.selected)
  local submenu = callback('register', 'submenu', raw.submenu, true)
  local run = callback('register', 'run', raw.run, submenu ~= nil)
  if submenu ~= nil and run ~= nil then
    error('menu register: ' .. id .. ' has run or submenu, not both', 3)
  end
  return {
    id = id,
    label = checkedLabel,
    group = checkedGroup,
    order = checkedOrder,
    icon = icon,
    enabled = enabled ~= false,
    disabledReason = reason('register', raw.disabledReason),
    selected = selected == true,
  },
    run :: (() -> ())?,
    submenu :: (() -> unknown)?
end

-- A panel action's reason is a callback, so its metadata has no static reason and starts enabled.
function snapshot.panelAction(value: unknown): (Metadata, PanelCallbacks)
  local raw = plain('registerPanelAction', 'action', value)
  plugin.rejectUnknownFields('menu registerPanelAction', raw, PANEL_ACTION_KEYS, 2)
  local id = snapshot.id('registerPanelAction', raw.id)
  local checkedLabel = label('registerPanelAction', raw.label)
  local checkedGroup = group('registerPanelAction', raw.group)
  local icon = svg('registerPanelAction', raw.icon)
  local offers = callback('registerPanelAction', 'offers', raw.offers, true)
  local disabledReason = callback('registerPanelAction', 'disabledReason', raw.disabledReason, true)
  local trailing = callback('registerPanelAction', 'trailing', raw.trailing, true)
  local run = callback('registerPanelAction', 'run', raw.run, false)
  return {
    id = id,
    label = checkedLabel,
    group = checkedGroup,
    icon = icon,
    enabled = true,
    disabledReason = nil,
    selected = false,
  }, {
    offers = offers :: ((vocabulary.Surface) -> boolean)?,
    disabledReason = disabledReason :: ((vocabulary.Surface) -> string?)?,
    trailing = trailing :: ((vocabulary.Surface) -> string?)?,
    run = run :: (vocabulary.Surface) -> (),
  }
end

function snapshot.state(value: unknown): contract.State
  local raw = plain('update', 'state', value)
  plugin.rejectUnknownFields('menu update', raw, STATE_KEYS, 2)
  return state(raw)
end

function snapshot.panelState(value: unknown): contract.State
  local raw = plain('update', 'state', value)
  plugin.rejectUnknownFields('menu update', raw, PANEL_STATE_KEYS, 2)
  return state(raw)
end

return snapshot
