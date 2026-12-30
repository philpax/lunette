-- Tells which of the inputs that the panel lists the user is using, from the keys, the buttons, and the wheel. A use lasts
-- while its key or button is held and for a moment after, so that a tap can be read too.

local lunette = require '@lunette'
local bindings = require '@lunette-contracts/bindings'

local activity = {}

-- Seconds that a use stays after its key or button is let go, or after a turn of the wheel.
activity.LINGER = 0.5
-- The mouse motion from which a held button drags rather than clicks, in pixels or counts.
activity.DRAG = 8

export type Modifiers = { [lunette.ModifierName]: boolean }

-- One key, button, or wheel movement, with the modifiers that were held as it began.
export type Use = {
  kind: 'key' | 'mouse',
  control: string,
  modifiers: Modifiers,
  -- What a button is doing, and the class of what the cursor was on when it went down or the wheel turned.
  gesture: bindings.Gesture,
  surface: bindings.SurfaceClass?,
  travel: number,
  held: boolean,
  -- Seconds until a use that is no longer held ends.
  left: number,
}

export type State = {
  uses: { Use },
  -- Set when the uses have changed since they were last read.
  changed: boolean,
}

local OWN: { [string]: lunette.ModifierName } = {
  lshift = 'shift',
  rshift = 'shift',
  lctrl = 'control',
  rctrl = 'control',
  lalt = 'alt',
  ralt = 'alt',
  lgui = 'logo',
  rgui = 'logo',
}
local NAMES: { lunette.ModifierName } = { 'shift', 'control', 'alt', 'logo' }

function activity.new(): State
  return { uses = {}, changed = false }
end

local function begin(state: State, use: Use): ()
  for index = #state.uses, 1, -1 do
    local other = state.uses[index]
    if other.kind == use.kind and other.control == use.control then
      table.remove(state.uses, index)
    end
  end
  table.insert(state.uses, use)
  state.changed = true
end

function activity.key(state: State, key: string, modifiers: Modifiers): ()
  local held = table.clone(modifiers)
  -- A modifier does not modify itself.
  local own = OWN[key]
  if own then
    held[own] = false
  end
  begin(state, {
    kind = 'key',
    control = key,
    modifiers = held,
    gesture = 'hold',
    surface = nil,
    travel = 0,
    held = true,
    left = activity.LINGER,
  })
end

function activity.button(
  state: State,
  control: bindings.MouseControl,
  modifiers: Modifiers,
  surface: bindings.SurfaceClass
): ()
  begin(state, {
    kind = 'mouse',
    control = control,
    modifiers = table.clone(modifiers),
    gesture = 'tap',
    surface = surface,
    travel = 0,
    held = control ~= 'wheel',
    left = activity.LINGER,
  })
end

function activity.release(state: State, kind: 'key' | 'mouse', control: string): ()
  for _, use in state.uses do
    if use.kind == kind and use.control == control then
      use.held = false
    end
  end
end

function activity.move(state: State, dx: number, dy: number): ()
  for _, use in state.uses do
    if use.kind == 'mouse' and use.held and use.gesture == 'tap' then
      use.travel += math.abs(dx) + math.abs(dy)
      if use.travel >= activity.DRAG then
        use.gesture = 'drag'
        state.changed = true
      end
    end
  end
end

function activity.advance(state: State, dt: number): ()
  for index = #state.uses, 1, -1 do
    local use = state.uses[index]
    if not use.held then
      use.left -= dt
      if use.left <= 0 then
        table.remove(state.uses, index)
        state.changed = true
      end
    end
  end
end

local function sameModifiers(
  wanted: { read [number]: bindings.Modifier }?,
  held: Modifiers,
  modifier: lunette.ModifierName
): boolean
  local asked: Modifiers = {}
  for _, name in wanted or {} do
    asked[if name == 'lunette' then modifier else name :: lunette.ModifierName] = true
  end
  for _, name in NAMES do
    if (asked[name] == true) ~= (held[name] == true) then
      return false
    end
  end
  return true
end

-- Whether the user is using the input. `modifier` is the lunette modifier that the configuration chose.
function activity.using(state: State, input: bindings.Input, modifier: lunette.ModifierName): boolean
  for _, use in state.uses do
    if input.kind == 'key' and use.kind == 'key' then
      if
        table.find(input.controls :: { string }, use.control)
        and sameModifiers(input.modifiers, use.modifiers, modifier)
      then
        return true
      end
    elseif input.kind == 'mouse' and use.kind == 'mouse' then
      local gestures, surfaces = input.gestures, input.surfaces
      if
        table.find(input.controls :: { string }, use.control)
        and sameModifiers(input.modifiers, use.modifiers, modifier)
        and (use.control == 'wheel' or gestures == nil or table.find(gestures :: { string }, use.gesture) ~= nil)
        and (surfaces == nil or table.find(surfaces :: { string? }, use.surface) ~= nil)
      then
        return true
      end
    end
  end
  return false
end

return activity
