-- Validates the inputs of a binding registration and decides when two inputs are the same: the same kind, and
-- overlapping controls, gestures, hands, and surface classes with equal modifier sets. A missing hand or surface list
-- covers every hand or class. Validation answers a problem rather than raising, so the service raises at its caller.

local lunette = require '@lunette'
local contract = require '@lunette-contracts/bindings'

local identity = {}

-- One input in a canonical form, with the lunette modifier resolved. Lists are sorted and hold each value once.
export type Normal = {
  read kind: Kind,
  read controls: { string },
  read gestures: { contract.Gesture },
  read hold: number?,
  -- The chord modifiers in canonical order, and the same joined by `+`, empty for none.
  read modifiers: { lunette.ModifierName },
  read chord: string,
  read hands: { contract.Hand }?,
  read surfaces: { contract.SurfaceClass }?,
  -- The input as inspection reports it, with the lunette modifier resolved.
  read input: contract.Input,
}

-- The inputs of one method, and the label that names them.
export type Method = {
  read label: string,
  read inputs: { Normal },
}

type Kind = 'key' | 'mouse' | 'controller' | 'hand'

-- The chord modifiers in canonical order, which is also the order a label names them in.
identity.CHORD_MODIFIERS = table.freeze { 'logo', 'control', 'alt', 'shift' } :: { lunette.ModifierName }
local RANK: { [string]: number } = {}
for index, name in identity.CHORD_MODIFIERS do
  RANK[name] = index
end

local function set(values: { string }): { [string]: boolean }
  local result: { [string]: boolean } = {}
  for _, value in values do
    result[value] = true
  end
  return table.freeze(result)
end

local GESTURES = set { 'tap', 'hold', 'drag', 'double-tap' }
local SURFACES = set { 'content', 'titlebar', 'frame-edge', 'handle', 'empty' }
local HANDS = set { 'left', 'right' }
local MOUSE = set { 'primary', 'secondary', 'middle', 'wheel' }
local CONTROLLER = set {
  'trigger',
  'grip',
  'thumbstick-press',
  'thumbstick-up',
  'thumbstick-down',
  'thumbstick-left',
  'thumbstick-right',
  'lower-face',
  'upper-face',
  'thumbrest',
  'thumbtap',
  'touchpad',
  'menu',
  'dpad-up',
  'dpad-down',
  'dpad-left',
  'dpad-right',
  'shoulder',
  'nib',
}
local HAND = set { 'pinch', 'grasp' }
local MODIFIERS = set { 'control', 'alt', 'logo', 'shift', 'lunette' }

-- The kinds each method takes, and the fields each kind takes.
local KINDS: { [contract.Method]: { [string]: boolean } } = {
  keyboardMouse = set { 'key', 'mouse' },
  controllers = set { 'controller' },
  hands = set { 'hand' },
}
local FIELDS: { [Kind]: { [string]: boolean } } = {
  key = set { 'kind', 'controls', 'modifiers', 'gestures', 'hold' },
  mouse = set { 'kind', 'controls', 'modifiers', 'gestures', 'surfaces' },
  controller = set { 'kind', 'controls', 'hands', 'gestures', 'hold', 'surfaces' },
  hand = set { 'kind', 'controls', 'hands', 'gestures', 'hold', 'surfaces' },
}
local CONTROLS: { [Kind]: { [string]: boolean }? } = {
  mouse = MOUSE,
  controller = CONTROLLER,
  hand = HAND,
}

-- Answers a sorted list of the distinct strings in `value`, or a problem naming `field`.
local function list(
  value: unknown,
  field: string,
  allowed: { [string]: boolean }?,
  names: string,
  empty: boolean?
): ({ string }?, string?)
  if type(value) ~= 'table' or getmetatable(value) ~= nil then
    return nil, `{field} is a list of {names}, not a {type(value)}`
  end
  local raw = value :: { [unknown]: unknown }
  local count = 0
  for _ in raw do
    count += 1
  end
  if (count == 0 and not empty) or count ~= #(raw :: { unknown }) then
    return nil, `{field} is a {if empty then '' else 'nonempty '}list of {names}`
  end
  local seen: { [string]: boolean } = {}
  local result: { string } = {}
  for index, item in ipairs(raw :: { unknown }) do
    if type(item) ~= 'string' or item == '' or (allowed and not allowed[item]) then
      return nil, `{field}[{index}] is not one of the {names}: {tostring(item)}`
    end
    if seen[item] then
      return nil, `{field} names {item} twice`
    end
    seen[item] = true
    result[#result + 1] = item
  end
  table.sort(result)
  return result, nil
end

local function sortModifiers(modifiers: { lunette.ModifierName }): ()
  table.sort(modifiers, function(first: lunette.ModifierName, second: lunette.ModifierName): boolean
    return RANK[first] < RANK[second]
  end)
end

-- Answers one input in canonical form, or a problem naming `field`.
local function normal(
  value: unknown,
  field: string,
  method: contract.Method,
  lunetteModifier: lunette.ModifierName
): (Normal?, string?)
  if type(value) ~= 'table' or getmetatable(value) ~= nil then
    return nil, `{field} is a table of fields, not a {type(value)}`
  end
  local raw = value :: { [unknown]: unknown }
  local kind = raw.kind
  if type(kind) ~= 'string' or not KINDS[method][kind] then
    local kinds: { string } = {}
    for name in KINDS[method] do
      kinds[#kinds + 1] = name
    end
    table.sort(kinds)
    return nil, `{field}.kind is one of {table.concat(kinds, ', ')}, not {tostring(kind)}`
  end
  local inputKind = kind :: Kind
  for key in raw do
    if type(key) ~= 'string' or not FIELDS[inputKind][key] then
      return nil, `{field} has an unknown field {tostring(key)} for a {inputKind} input`
    end
  end
  local controls, controlProblem =
    list(raw.controls, field .. '.controls', CONTROLS[inputKind], inputKind .. ' controls')
  if not controls then
    return nil, controlProblem
  end
  local gestures: { string } = { 'tap' }
  if raw.gestures ~= nil then
    local given, problem = list(raw.gestures, field .. '.gestures', GESTURES, 'gestures')
    if not given then
      return nil, problem
    end
    gestures = given
  end
  local hold = raw.hold
  if hold ~= nil then
    if type(hold) ~= 'number' or not (hold > 0) or hold == math.huge then
      return nil, `{field}.hold is a positive number of seconds, not {tostring(hold)}`
    end
    if not table.find(gestures, 'hold') then
      return nil, `{field}.hold needs the hold gesture`
    end
  end
  local modifiers: { lunette.ModifierName } = {}
  if raw.modifiers ~= nil then
    local given, problem = list(raw.modifiers, field .. '.modifiers', MODIFIERS, 'modifiers', true)
    if not given then
      return nil, problem
    end
    for _, name in given do
      local resolved: lunette.ModifierName = if name == 'lunette'
        then lunetteModifier
        else (name :: unknown) :: lunette.ModifierName
      if table.find(modifiers, resolved) then
        return nil, `{field}.modifiers names {resolved} twice once the lunette modifier is {lunetteModifier}`
      end
      modifiers[#modifiers + 1] = resolved
    end
    sortModifiers(modifiers)
  end
  local hands: { string }? = nil
  if raw.hands ~= nil then
    local given, problem = list(raw.hands, field .. '.hands', HANDS, 'hands')
    if not given then
      return nil, problem
    end
    hands = given
  end
  local surfaces: { string }? = nil
  if raw.surfaces ~= nil then
    local given, problem = list(raw.surfaces, field .. '.surfaces', SURFACES, 'surface classes')
    if not given then
      return nil, problem
    end
    surfaces = given
  end
  local resolved: { [string]: unknown } = {
    kind = inputKind,
    controls = table.freeze(table.clone(controls)),
    gestures = table.freeze(table.clone(gestures)),
    hold = hold,
  }
  if inputKind == 'key' or inputKind == 'mouse' then
    resolved.modifiers = table.freeze(table.clone(modifiers))
  else
    resolved.hands = if hands then table.freeze(table.clone(hands)) else nil
  end
  if inputKind ~= 'key' then
    resolved.surfaces = if surfaces then table.freeze(table.clone(surfaces)) else nil
  end
  return table.freeze {
    kind = inputKind,
    controls = table.freeze(controls),
    gestures = table.freeze(gestures) :: { contract.Gesture },
    hold = hold :: number?,
    modifiers = table.freeze(modifiers),
    chord = table.concat(modifiers, '+'),
    hands = if hands then table.freeze(hands) :: { contract.Hand } else nil,
    surfaces = if surfaces then table.freeze(surfaces) :: { contract.SurfaceClass } else nil,
    input = table.freeze(resolved) :: any,
  },
    nil
end

-- Answers the inputs of one method in canonical form with their label, or a problem naming the method's field.
function identity.method(
  value: unknown,
  method: contract.Method,
  lunetteModifier: lunette.ModifierName
): (Method?, string?)
  if type(value) ~= 'table' or getmetatable(value) ~= nil then
    return nil, `{method} is a table of fields, not a {type(value)}`
  end
  local raw = value :: { [unknown]: unknown }
  for key in raw do
    if key ~= 'label' and key ~= 'inputs' then
      return nil, `{method} has an unknown field {tostring(key)}`
    end
  end
  local label = raw.label
  if label ~= nil and (type(label) ~= 'string' or label == '') then
    return nil, `{method}.label is a nonempty string, not {tostring(label)}`
  end
  local given = raw.inputs
  if type(given) ~= 'table' or #(given :: { unknown }) == 0 then
    return nil, `{method}.inputs is a nonempty list of inputs`
  end
  local inputs: { Normal } = {}
  for index, item in ipairs(given :: { unknown }) do
    local input, problem = normal(item, `{method}.inputs[{index}]`, method, lunetteModifier)
    if not input then
      return nil, problem
    end
    inputs[#inputs + 1] = input
  end
  return table.freeze {
    label = if label ~= nil then label :: string else identity.describe(inputs),
    inputs = table.freeze(inputs),
  },
    nil
end

-- Whether a list holds a value, for lists whose element type is a closed set.
function identity.has<T>(values: { read [number]: T }, value: T): boolean
  for index = 1, #values do
    if values[index] == value then
      return true
    end
  end
  return false
end

-- The chord modifiers among the modifiers an event reports, which leave out lock modifiers and AltGr.
function identity.chordOf(modifiers: { read [number]: lunette.ModifierName }): { [lunette.ModifierName]: boolean }
  local result: { [lunette.ModifierName]: boolean } = {}
  for index = 1, #modifiers do
    local name = modifiers[index]
    if RANK[name] then
      result[name] = true
    end
  end
  return result
end

-- The canonical string of a set of chord modifiers, as `Normal.chord` spells it.
function identity.chordString(held: { [lunette.ModifierName]: boolean }): string
  local names: { lunette.ModifierName } = {}
  for name in held do
    names[#names + 1] = name
  end
  sortModifiers(names)
  return table.concat(names, '+')
end

local function intersects<T>(first: { T }?, second: { T }?): boolean
  if first == nil or second == nil then
    return true
  end
  for _, value in first do
    if table.find(second, value) then
      return true
    end
  end
  return false
end

-- Two inputs are the same input when every part of them overlaps. Holds of different durations overlap, because the
-- longer hold passes through the shorter one.
function identity.overlaps(first: Normal, second: Normal): boolean
  return first.kind == second.kind
    and first.chord == second.chord
    and intersects(first.controls, second.controls)
    and intersects(first.gestures, second.gestures)
    and intersects(first.hands, second.hands)
    and intersects(first.surfaces, second.surfaces)
end

-- Whether a binding on the first input shadows one on the second from a less specific context: the same kind, an
-- equal modifier set, and overlapping controls, hands, and surface classes, whatever the gestures. A hold in a more
-- specific context therefore keeps a double-tap of the same control from running while that context applies.
function identity.shadows(first: Normal, second: Normal): boolean
  return first.kind == second.kind
    and first.chord == second.chord
    and intersects(first.controls, second.controls)
    and intersects(first.hands, second.hands)
    and intersects(first.surfaces, second.surfaces)
end

local function same<T>(first: { T }?, second: { T }?): boolean
  if first == nil or second == nil then
    return first == second
  end
  if #first ~= #second then
    return false
  end
  for index, value in first do
    if second[index] ~= value then
      return false
    end
  end
  return true
end

-- Whether two inputs are exactly equal, as a recovery binding's input equals the input its reservation holds.
function identity.equal(first: Normal, second: Normal): boolean
  return first.kind == second.kind
    and first.chord == second.chord
    and first.hold == second.hold
    and same(first.controls, second.controls)
    and same(first.gestures, second.gestures)
    and same(first.hands, second.hands)
    and same(first.surfaces, second.surfaces)
end

local MODIFIER_LABELS: { [string]: string } = { logo = 'Super', control = 'Ctrl', alt = 'Alt', shift = 'Shift' }

local KEY_LABELS: { [string]: string } = {
  ['return'] = 'Enter',
  kpenter = 'keypad Enter',
  pageup = 'Page Up',
  pagedown = 'Page Down',
  lshift = 'Shift',
  rshift = 'Shift',
  lctrl = 'Ctrl',
  rctrl = 'Ctrl',
  lalt = 'Alt',
  ralt = 'AltGr',
  lgui = 'Super',
  rgui = 'Super',
  capslock = 'Caps Lock',
  numlock = 'Num Lock',
  scrolllock = 'Scroll Lock',
}

local CONTROL_LABELS: { [string]: string } = {
  primary = 'primary button',
  secondary = 'secondary button',
  middle = 'middle button',
  wheel = 'wheel',
  trigger = 'trigger',
  grip = 'grip',
  ['thumbstick-press'] = 'thumbstick press',
  ['thumbstick-up'] = 'thumbstick up',
  ['thumbstick-down'] = 'thumbstick down',
  ['thumbstick-left'] = 'thumbstick left',
  ['thumbstick-right'] = 'thumbstick right',
  ['lower-face'] = 'lower face button',
  ['upper-face'] = 'upper face button',
  ['dpad-up'] = 'D-pad up',
  ['dpad-down'] = 'D-pad down',
  ['dpad-left'] = 'D-pad left',
  ['dpad-right'] = 'D-pad right',
}

local SURFACE_LABELS: { [string]: string } = {
  content = 'content',
  titlebar = 'a titlebar',
  ['frame-edge'] = 'a frame edge',
  handle = 'a handle',
  empty = 'empty space',
}

local function capitalised(text: string): string
  return string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2)
end

-- Joins names as prose: `A`, `A or B`, or `A, B, or C`.
local function alternatives(names: { string }): string
  if #names <= 2 then
    return table.concat(names, ' or ')
  end
  return table.concat(names, ', ', 1, #names - 1) .. ', or ' .. names[#names]
end

function identity.keyLabel(key: string): string
  local known = KEY_LABELS[key]
  if known then
    return known
  end
  return capitalised(key)
end

local function describeInput(input: Normal): string
  local names: { string } = {}
  for _, control in input.controls do
    local name = if input.kind == 'key' then identity.keyLabel(control) else CONTROL_LABELS[control] or control
    if not table.find(names, name) then
      names[#names + 1] = name
    end
  end
  local prefix = ''
  for _, modifier in input.modifiers do
    prefix ..= MODIFIER_LABELS[modifier] .. '+'
  end
  local text = alternatives(names)
  if prefix ~= '' then
    text = prefix .. text
  end
  local gestures = input.gestures
  if #gestures == 1 and gestures[1] == 'hold' then
    text = 'Hold ' .. text
    if input.hold then
      text ..= ` for {input.hold} seconds`
    end
  elseif #gestures == 1 and gestures[1] == 'double-tap' then
    text = 'Double-tap ' .. text
  elseif #gestures == 1 and gestures[1] == 'drag' then
    text ..= ' drag'
  end
  local hands = input.hands
  if hands and #hands == 1 then
    text ..= ` of the {hands[1]} hand`
  end
  local surfaces = input.surfaces
  if surfaces then
    local places: { string } = {}
    for _, surface in surfaces do
      places[#places + 1] = SURFACE_LABELS[surface]
    end
    text ..= ' on ' .. alternatives(places)
  end
  return capitalised(text)
end

-- A label built from the inputs, such as `Super+Escape` or `Trigger on content`.
function identity.describe(inputs: { Normal }): string
  local parts: { string } = {}
  for _, input in inputs do
    parts[#parts + 1] = describeInput(input)
  end
  return alternatives(parts)
end

return identity
