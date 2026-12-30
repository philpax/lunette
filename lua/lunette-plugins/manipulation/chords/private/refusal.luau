-- Withholds the input that a user types after a manipulation's chord from the content when the manipulation did not start.
-- The chord, a value, and Return are one motion of the hands, so a refused chord would otherwise type the value and Return
-- into an application. It lasts for a moment after the latest key, or until the manipulation would have ended, or until a
-- key that no manipulation takes.
local frame = require '@lunette-contracts/frame'
local keys = require '@lunette-contracts/keys'
local modal = require './modal'

local refusal = {}

-- Seconds after the latest key that further ones are withheld.
refusal.INTERVAL = 1

-- `remaining` is nil while no refused manipulation withholds anything.
export type State = { remaining: number? }

local TAKEN: { [string]: boolean } = { backspace = true, tab = true }
for _, key in modal.CHARACTER_KEYS do
  TAKEN[key] = true
end

-- The keys and the buttons that commit or cancel a manipulation.
local ENDS: { [string]: boolean } = { ['return'] = true, kpenter = true, escape = true }
local BUTTONS: { [number]: boolean } = { true, true }

function refusal.new(): State
  return { remaining = nil }
end

function refusal.begin(state: State): ()
  state.remaining = refusal.INTERVAL
end

function refusal.clear(state: State): ()
  state.remaining = nil
end

function refusal.tick(state: State, dt: number): ()
  local remaining = state.remaining
  if remaining then
    state.remaining = if remaining > dt then remaining - dt else nil
  end
end

-- Answers whether the press is withheld.
function refusal.key(state: State, event: frame.HostKeyEvent): boolean
  if state.remaining == nil then
    return false
  elseif event.code and keys.MODIFIER_KEYS[event.code] then
    return false
  end
  local taken = TAKEN[event.key] or modal.axisOf(event.key) ~= nil
  state.remaining = if taken then refusal.INTERVAL else nil
  return taken or ENDS[event.key] == true
end

function refusal.mouse(state: State, event: frame.HostMouseEvent): boolean
  if state.remaining == nil or event.kind ~= 'press' or not BUTTONS[event.button] then
    return false
  end
  state.remaining = nil
  return true
end

return refusal
