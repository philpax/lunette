-- The keys of mirror passthrough. Every key press goes to the host desktop as the key it is, as a KVM switch sends it,
-- except the chord that ends mirror passthrough. A modifier of that chord is held back while the chord could still
-- follow, and goes to the host once the next key shows that it does not, or once it is released alone, so the host
-- never receives part of the ending chord. A key pressed on the host is released there when the frame's key state
-- stops reporting it, even after mirror passthrough ends. docs/development/ui/manipulation.md#mirror-passthrough
-- records the design.
local lunette = require '@lunette'
local frame = require '@lunette-contracts/frame'

local passthrough = {}

-- Where the keys go: the mirror's host sink, and the frame's key state.
export type Host = {
  read key: (code: number, pressed: boolean) -> boolean,
  read isDown: (KeyCode) -> boolean,
}

-- The chord that ends mirror passthrough: its key and its exact chord modifiers.
export type Chord = {
  read key: KeyCode,
  read modifiers: { [lunette.ModifierName]: boolean },
}

export type Keys = {
  -- The evdev codes pressed on the host and not yet released, with their keys.
  held: { [number]: KeyCode },
  -- Modifier presses held back in press order.
  withheld: { frame.HostKeyEvent },
}

local MODIFIER_OF: { [string]: lunette.ModifierName } = {
  lctrl = 'control',
  rctrl = 'control',
  lalt = 'alt',
  lgui = 'logo',
  rgui = 'logo',
  lshift = 'shift',
  rshift = 'shift',
}

local CHORD_MODIFIERS: { [lunette.ModifierName]: boolean } = { control = true, alt = true, logo = true, shift = true }

function passthrough.new(): Keys
  return { held = {}, withheld = {} }
end

local function send(keys: Keys, event: frame.HostKeyEvent, host: Host): ()
  local code = event.code
  if code and not keys.held[code] and host.key(code, true) then
    keys.held[code] = event.key
  end
end

-- Sends the withheld modifiers to the host, as a mouse press or the wheel does before it goes there, so a modifier
-- held with a mouse gesture, such as Super with a drag, reaches the host with it.
function passthrough.flush(keys: Keys, host: Host): ()
  local withheld = keys.withheld
  keys.withheld = {}
  for _, event in withheld do
    send(keys, event, host)
  end
end

local flush = passthrough.flush

-- The chord modifiers held now, from the frame's key state.
local function heldModifiers(host: Host): { [lunette.ModifierName]: boolean }
  local held: { [lunette.ModifierName]: boolean } = {}
  for key, name in MODIFIER_OF do
    if host.isDown(key :: KeyCode) then
      held[name] = true
    end
  end
  return held
end

local function exactly(held: { [lunette.ModifierName]: boolean }, wanted: { [lunette.ModifierName]: boolean }): boolean
  for name in CHORD_MODIFIERS do
    if (held[name] == true) ~= (wanted[name] == true) then
      return false
    end
  end
  return true
end

local function within(held: { [lunette.ModifierName]: boolean }, wanted: { [lunette.ModifierName]: boolean }): boolean
  for name in held do
    if not wanted[name] then
      return false
    end
  end
  return true
end

local function includes(set: { [lunette.ModifierName]: boolean }, name: lunette.ModifierName): boolean
  return set[name] == true
end

-- Releases on the host the keys the key state no longer reports, and sends a withheld modifier that was released
-- alone, with its release.
function passthrough.sync(keys: Keys, host: Host): ()
  for _, event in keys.withheld do
    if not host.isDown(event.key) then
      flush(keys, host)
      break
    end
  end
  for code, key in table.clone(keys.held) do
    if not host.isDown(key) then
      keys.held[code] = nil
      host.key(code, false)
    end
  end
end

-- Takes a key press during mirror passthrough. Answers true when the press completes the chord that ends it, which
-- reaches the host neither whole nor in part. A repeat goes nowhere, because the host repeats a held key itself.
function passthrough.press(keys: Keys, event: frame.HostKeyEvent, chord: Chord, host: Host): boolean
  passthrough.sync(keys, host)
  if event.isRepeat then
    return false
  end
  local held = heldModifiers(host)
  if event.key == chord.key and exactly(held, chord.modifiers) then
    keys.withheld = {}
    return true
  end
  local modifier = MODIFIER_OF[event.key]
  if modifier ~= nil and includes(chord.modifiers, modifier) and within(held, chord.modifiers) then
    table.insert(keys.withheld, event)
    return false
  end
  flush(keys, host)
  send(keys, event, host)
  return false
end

-- Forgets every key without releasing it, when the host already released them, as capture does when it ends.
function passthrough.forget(keys: Keys): ()
  table.clear(keys.held)
  keys.withheld = {}
end

-- Releases on the host every key still held there, as when the plugin stops.
function passthrough.release(keys: Keys, host: Host): ()
  keys.withheld = {}
  for code in table.clone(keys.held) do
    keys.held[code] = nil
    host.key(code, false)
  end
end

return passthrough
