-- Holds key routing for at most one session. The holder receives every key press and text event before the bindings
-- broker and the focused route, and consumes each one. The frame dispatches presses only, and a consumed press never
-- reaches another sink, so neither does its release. A key that the holder consumed stays consumed, repeats included,
-- until it is released, so a key still held when the session ends produces no press elsewhere.
local frame = require '@lunette-contracts/frame'

local keyRouting = {}

-- What the holding session receives.
export type Holder = {
  read key: (frame.HostKeyEvent) -> (),
  read text: (frame.HostTextEvent) -> (),
}

export type State = {
  holder: Holder?,
  -- The keys the holder consumed that may still be held.
  consumed: { [KeyCode]: boolean },
}

function keyRouting.new(): State
  return { holder = nil, consumed = {} }
end

-- The modifier keys, whose presses stay with a coalescing session that holds key routing. A press of any other key
-- commits that session first and then follows the normal routing order.
local MODIFIERS: { [string]: boolean } = {
  lshift = true,
  rshift = true,
  lctrl = true,
  rctrl = true,
  lalt = true,
  ralt = true,
  lgui = true,
  rgui = true,
}

function keyRouting.modifier(key: KeyCode): boolean
  return MODIFIERS[key] == true
end

-- Answers whether the press is consumed: by the holder, or as a repeat of a key that a holder consumed and that has
-- not been released since.
function keyRouting.key(state: State, event: frame.HostKeyEvent): boolean
  local holder = state.holder
  if holder then
    state.consumed[event.key] = true
    holder.key(event)
    return true
  end
  if state.consumed[event.key] then
    if event.isRepeat then
      return true
    end
    -- A fresh press shows that the key was released since the holder consumed it.
    state.consumed[event.key] = nil
  end
  return false
end

function keyRouting.text(state: State, event: frame.HostTextEvent): boolean
  local holder = state.holder
  if holder then
    holder.text(event)
    return true
  end
  return false
end

-- Forgets the consumed keys that are no longer held.
function keyRouting.released(state: State, isDown: (KeyCode) -> boolean): ()
  for key in table.clone(state.consumed) do
    if not isDown(key) then
      state.consumed[key] = nil
    end
  end
end

return keyRouting
