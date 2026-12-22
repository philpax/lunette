-- Mouse button state between frames. A press that is released before the next frame is still reported down for that
-- frame, so a quick click reaches the pointer as a press and a release.

local lunette = require '@lunette'
local frame = require '@lunette-contracts/frame'

local buttons = {}

export type State = {
  -- Buttons physically down, each with the source that reported its press.
  held: { [lunette.PointerButton]: frame.InputSource },
  -- Buttons pressed since the last sample.
  pressed: { [lunette.PointerButton]: boolean },
  -- Whether a button went down or up since the last sample.
  changed: boolean,
}

-- LÖVR numbers mouse buttons from 1: primary, secondary, then middle, and captured side buttons follow.
local BY_NUMBER: { [number]: lunette.PointerButton } = { 'left', 'right', 'middle' }
local ON_HOST: { [number]: lunette.PointerButton } = { 'left', 'right', 'middle', 'back', 'forward' }

function buttons.new(): State
  return { held = {}, pressed = {}, changed = false }
end

-- The pointer button for a LÖVR mouse button number, or nil for a button the pointer does not map.
function buttons.fromNumber(number: number): lunette.PointerButton?
  return BY_NUMBER[number]
end

-- The host button for a LÖVR mouse button number, which relative mouse mode sends, side buttons included.
function buttons.onHost(number: number): lunette.PointerButton?
  return ON_HOST[number]
end

function buttons.press(state: State, button: lunette.PointerButton, source: frame.InputSource): ()
  state.held[button] = source
  state.pressed[button] = true
  state.changed = true
end

function buttons.release(state: State, button: lunette.PointerButton): ()
  state.held[button] = nil
  state.changed = true
end

-- Forgets the buttons that a source holds, whose releases will not arrive, together with their presses since the last
-- sample, so no later sample reports them down. Answers whether the source held any.
function buttons.forget(state: State, source: frame.InputSource): boolean
  local forgot = false
  for button, holder in table.clone(state.held) do
    if holder == source then
      state.held[button] = nil
      state.pressed[button] = nil
      forgot = true
    end
  end
  return forgot
end

-- Forgets every button and every press since the last sample, as when relative mouse mode takes the mouse: the
-- releases then go to the host desktop, so no later sample may report the buttons down.
function buttons.clear(state: State): ()
  table.clear(state.held)
  table.clear(state.pressed)
  state.changed = false
end

-- Whether any button is physically down.
function buttons.holding(state: State): boolean
  return next(state.held) ~= nil
end

-- Whether a press or a release waits for the next sample.
function buttons.waiting(state: State): boolean
  return state.changed
end

-- Whether a press that waits for the next sample has already been released, so its release follows in the one after.
function buttons.clicked(state: State): boolean
  for button in state.pressed do
    if state.held[button] == nil then
      return true
    end
  end
  return false
end

-- The buttons to report this frame. Sampling ends the frame's latched presses.
function buttons.sample(state: State): { [lunette.PointerButton]: boolean }
  local result: { [lunette.PointerButton]: boolean } = {}
  for button in state.held do
    result[button] = true
  end
  for button in state.pressed do
    result[button] = true
  end
  table.clear(state.pressed)
  state.changed = false
  return result
end

return buttons
