-- The native bindings: the capture chord, which every context reserves, and the safe mode bindings, which safe mode
-- reserves. The native layer recognises them before Lua dispatch and reports them through `lunette.nativeBindings`
-- under the pseudo-entry ids `native/capture` and `native/safe-mode`.
-- docs/development/native/host-desktop.md#activation-and-release owns the capture chord.

local lunette = require '@lunette'
local contract = require '@lunette-contracts/bindings'
local identity = require './identity'

local native = {}

export type Entry = 'native/capture' | 'native/safe-mode'

export type Binding = {
  read entry: Entry,
  read name: string,
  read title: string,
  read description: string,
  read availability: contract.Availability?,
  read keyboardMouse: contract.Inputs?,
  read controllers: contract.Inputs?,
  read hands: contract.Inputs?,
  read reserved: contract.Reservation,
}

local ENTRIES: { [string]: Entry } =
  { ['native/capture'] = 'native/capture', ['native/safe-mode'] = 'native/safe-mode' }

-- The modifier a native key names, which stands for either side of the keyboard, and the keys on both sides.
local MODIFIERS: { [string]: { read name: contract.Modifier, read sides: { KeyCode } } } = {
  lctrl = { name = 'control', sides = { 'lctrl', 'rctrl' } },
  lshift = { name = 'shift', sides = { 'lshift', 'rshift' } },
  lalt = { name = 'alt', sides = { 'lalt', 'ralt' } },
  lgui = { name = 'logo', sides = { 'lgui', 'rgui' } },
}

-- LÖVR's names for the controller buttons that name one role on every profile, with the label of the button held on
-- both hands. A face button's role depends on the profile, so a native binding cannot name one.
local CONTROLLER_BUTTONS: { [string]: { read control: contract.ControllerControl, read plural: string } } = {
  trigger = { control = 'trigger', plural = 'triggers' },
  grip = { control = 'grip', plural = 'grips' },
  thumbstick = { control = 'thumbstick-press', plural = 'thumbstick presses' },
  touchpad = { control = 'touchpad', plural = 'touchpads' },
  menu = { control = 'menu', plural = 'menu buttons' },
}

-- The keys held together as chords: one for each key that can go down last with the modifiers already held. Those are
-- the keys that are no modifier, or every key of a chord of modifiers alone.
local function keyboardMouse(keys: { KeyCode }): contract.Inputs
  local last: { KeyCode } = {}
  for _, key in keys do
    if not MODIFIERS[key] then
      table.insert(last, key)
    end
  end
  if #last == 0 then
    last = keys
  end
  local inputs: { contract.Input } = {}
  for _, key in last do
    local modifiers: { contract.Modifier } = {}
    for _, held in keys do
      if held ~= key and MODIFIERS[held] then
        table.insert(modifiers, MODIFIERS[held].name)
      end
    end
    local controls = if MODIFIERS[key] then MODIFIERS[key].sides else { key }
    local input: contract.KeyInput = { kind = 'key', controls = controls, modifiers = modifiers }
    table.insert(inputs, input)
  end
  -- Several inputs read as alternatives, and these are one chord.
  local label: string? = nil
  if #inputs > 1 then
    local names: { string } = {}
    for _, key in keys do
      table.insert(names, identity.keyLabel(key))
    end
    label = table.concat(names, '+')
  end
  return { label = label, inputs = inputs }
end

local function controllers(id: string, input: lunette.NativeControllerInput): contract.Inputs
  local button = CONTROLLER_BUTTONS[input.button]
  if not button then
    error(`bindings: the native binding {id} holds the controller button {input.button}, which names no role`, 0)
  end
  local hold = input.hold
  if type(hold) ~= 'number' or hold ~= hold or hold <= 0 or hold == math.huge then
    error(`bindings: the native binding {id} holds for {tostring(hold)} seconds, not a positive finite duration`, 0)
  end
  local inputs: { contract.Input } = {
    {
      kind = 'controller',
      controls = { button.control },
      hands = { 'left', 'right' },
      gestures = { 'hold' },
      hold = hold,
    },
  }
  return { label = `Hold both {button.plural} for {hold} seconds`, inputs = inputs }
end

local function convert(given: lunette.NativeBinding): Binding
  local id = given.id
  local entry = ENTRIES[given.entry]
  if not entry then
    error(`bindings: the native binding {id} has the entry {given.entry}, not native/capture or native/safe-mode`, 0)
  end
  local prefix = entry .. '.'
  if string.sub(id, 1, #prefix) ~= prefix or #id == #prefix then
    error(`bindings: the native binding id {id} is not a name under {entry}`, 0)
  end
  local context = given.context
  if context ~= 'always' and context ~= 'safe-mode' then
    error(`bindings: the native binding {id} has the context {tostring(context)}, not always or safe-mode`, 0)
  end
  if #given.keys == 0 and not given.controllers then
    error(`bindings: the native binding {id} names no input`, 0)
  end
  local safeMode = context == 'safe-mode'
  local binding: Binding = {
    entry = entry,
    name = string.sub(id, #prefix + 1),
    title = given.title,
    description = given.description,
    availability = if safeMode then 'safe-mode' else nil,
    keyboardMouse = if #given.keys > 0 then keyboardMouse(given.keys) else nil,
    controllers = if given.controllers then controllers(id, given.controllers) else nil,
    hands = nil,
    reserved = if safeMode then 'safe-mode' else 'every-context',
  }
  return table.freeze(binding)
end

-- Answers the native bindings in the bindings vocabulary. A binding that the vocabulary cannot express raises rather
-- than being left out, because leaving it out would leave its input unreserved.
function native.bindings(): { Binding }
  local result: { Binding } = {}
  for _, given in lunette.nativeBindings() do
    result[#result + 1] = convert(given)
  end
  return result
end

return native
