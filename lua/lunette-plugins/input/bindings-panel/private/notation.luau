-- Writes a binding's mouse and keyboard inputs in the few characters that a column holds, such as `Super+Shift+wheel` or
-- `Drag titlebar`. The bindings reference writes the same inputs out in full.

local lunette = require '@lunette'
local bindings = require '@lunette-contracts/bindings'

local notation = {}

-- The text of an input, and the inputs that read alike.
export type Named = { read text: string, read inputs: { bindings.Input } }

local MODIFIERS: { [bindings.Modifier]: string } = {
  control = 'Ctrl',
  alt = 'Alt',
  logo = 'Super',
  shift = 'Shift',
}
local MODIFIER_ORDER: { bindings.Modifier } = { 'logo', 'control', 'alt', 'shift' }

local KEYS: { [string]: string } = {
  ['return'] = 'Enter',
  escape = 'Esc',
  backspace = 'Backspace',
  delete = 'Delete',
  insert = 'Insert',
  space = 'Space',
  tab = 'Tab',
  home = 'Home',
  ['end'] = 'End',
  pageup = 'PgUp',
  pagedown = 'PgDn',
  left = 'Left',
  right = 'Right',
  up = 'Up',
  down = 'Down',
  lshift = 'Shift',
  rshift = 'Shift',
  lctrl = 'Ctrl',
  rctrl = 'Ctrl',
  lalt = 'Alt',
  ralt = 'Alt',
  lgui = 'Super',
  rgui = 'Super',
}

-- Keys that read as one name when a binding takes them all. A key that a set covers is left out of the list after it.
local SETS: { { read name: string, read keys: { string } } } = {
  { name = 'Arrows', keys = { 'left', 'right', 'up', 'down' } },
  { name = 'WASD', keys = { 'w', 'a', 's', 'd' } },
  { name = 'PgUp/Dn', keys = { 'pageup', 'pagedown' } },
  { name = '0-9', keys = { '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' } },
  { name = '1-9', keys = { '1', '2', '3', '4', '5', '6', '7', '8', '9' } },
}

local BUTTONS: { [bindings.MouseControl]: string } = { primary = '', secondary = 'right ', middle = 'middle ' }

local WHERE: { [bindings.SurfaceClass]: string } = {
  titlebar = ' titlebar',
  ['frame-edge'] = ' frame edge',
  handle = ' corner dot',
  empty = ' empty space',
}

local function capitalised(text: string): string
  return string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2)
end

local function keyName(key: string): string
  return KEYS[key] or capitalised(key)
end

local function keys(controls: { read [number]: string }): string
  local left: { [string]: boolean } = {}
  for _, key in controls do
    left[key] = true
  end
  -- The keypad's twin of a key adds nothing to read.
  for key in table.clone(left) do
    local twin = string.match(key, '^kp(.+)$')
    if twin and (left[twin] or (twin == 'enter' and left['return'])) then
      left[key] = nil
    end
  end
  local names: { string } = {}
  for _, set in SETS do
    local whole = true
    for _, key in set.keys do
      whole = whole and left[key] == true
    end
    if whole then
      names[#names + 1] = set.name
      for _, key in set.keys do
        left[key] = nil
      end
    end
  end
  for _, key in controls do
    local name = keyName(key)
    if left[key] and not table.find(names, name) then
      names[#names + 1] = name
    end
  end
  return table.concat(names, ' ')
end

local function prefix(modifiers: { read [number]: bindings.Modifier }?, lunetteModifier: lunette.ModifierName): string
  local held: { [bindings.Modifier]: boolean } = {}
  for _, modifier in modifiers or {} do
    held[if modifier == 'lunette' then lunetteModifier :: bindings.Modifier else modifier] = true
  end
  local text = ''
  for _, modifier in MODIFIER_ORDER do
    if held[modifier] then
      text ..= MODIFIERS[modifier] .. '+'
    end
  end
  return text
end

local function only(gestures: { read [number]: bindings.Gesture }?, gesture: bindings.Gesture): boolean
  return gestures ~= nil and #gestures == 1 and gestures[1] == gesture
end

local function mouse(input: bindings.MouseInput, modifiers: string): string
  local controls = input.controls
  local surfaces = input.surfaces
  local where = if surfaces and #surfaces == 1 then WHERE[surfaces[1]] or '' else ''
  local text: string
  if #controls > 1 then
    text = 'any button'
  elseif controls[1] == 'wheel' then
    text = 'wheel'
  else
    local verb = if only(input.gestures, 'drag')
      then 'drag'
      elseif only(input.gestures, 'double-tap') then 'double-click'
      else 'click'
    text = BUTTONS[controls[1]] .. verb
  end
  -- A modifier or a button's name leaves no room in the column for the longer words.
  if where == WHERE.empty and (modifiers ~= '' or controls[1] ~= 'primary') then
    where = ' in space'
  elseif where == WHERE.handle and modifiers ~= '' then
    where = ' dot'
  end
  return if modifiers == '' then capitalised(text) .. where else modifiers .. text .. where
end

local function describe(input: bindings.Input, modifier: lunette.ModifierName): string?
  if input.kind == 'key' then
    return prefix(input.modifiers, modifier) .. keys(input.controls :: { read [number]: string })
  elseif input.kind == 'mouse' then
    return mouse(input, prefix(input.modifiers, modifier))
  end
  return nil
end

-- Each of a binding's inputs on its own, or only those of one kind.
function notation.list(
  described: bindings.Described,
  modifier: lunette.ModifierName,
  kind: ('mouse' | 'key')?
): { Named }
  local parts: { Named } = {}
  local byText: { [string]: Named } = {}
  for _, input in described.inputs do
    local text = if kind == nil or input.kind == kind then describe(input, modifier) else nil
    local named = if text then byText[text] else nil
    if named then
      table.insert(named.inputs, input)
    elseif text then
      local part: Named = { text = text, inputs = { input } }
      byText[text] = part
      parts[#parts + 1] = part
    end
  end
  return parts
end

-- A binding's inputs in one phrase.
function notation.of(described: bindings.Described, modifier: lunette.ModifierName): string
  local texts: { string } = {}
  for index, named in notation.list(described, modifier) do
    texts[index] = named.text
  end
  return table.concat(texts, ' or ')
end

return notation
