-- The double-tap that cancels a grab: two taps of the upper face button of a hand that holds the target. A hold of the same
-- button is the increment modifier, so a press counts as a tap only once it is released soon after it started, and the
-- second release is what cancels.
local doubleTap = {}

-- Seconds between the starts of the two taps within which they count as a pair.
doubleTap.WINDOW = 0.5
-- The longest press, in seconds, that counts as a tap.
doubleTap.TAP = 0.2

export type DoubleTap = {
  down: boolean,
  -- Seconds that the current press has lasted, or nil when it can be no tap.
  pressed: number?,
  -- Seconds since an unpaired tap started, or nil when the next tap is a first one.
  sinceTap: number?,
}

-- The button counts as held at first, so one held since before the grab is not a tap.
function doubleTap.new(): DoubleTap
  return { down = true, pressed = nil, sinceTap = nil }
end

-- Advances the gesture by a frame and answers whether the second tap ended on this frame. While the binding does not
-- apply, the button is followed without counting, so a tap from that time never pairs with one after it.
function doubleTap.step(state: DoubleTap, down: boolean, applies: boolean, dt: number): boolean
  local before = state.down
  state.down = down
  if not applies then
    state.pressed, state.sinceTap = nil, nil
    return false
  end
  local since = if state.sinceTap then state.sinceTap + dt else nil
  local lasted = if state.pressed then state.pressed + dt else nil
  state.sinceTap = since
  if down then
    state.pressed = if before then lasted else 0
    return false
  end
  state.pressed = nil
  if not before or lasted == nil then
    return false
  elseif lasted > doubleTap.TAP then
    -- A hold between two taps parts them.
    state.sinceTap = nil
    return false
  elseif since and since - lasted < doubleTap.WINDOW then
    state.sinceTap = nil
    return true
  end
  state.sinceTap = lasted
  return false
end

return doubleTap
