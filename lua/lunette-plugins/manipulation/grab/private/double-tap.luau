-- The double-tap that cancels a grab: two presses of the upper face button of a hand that holds the target.
local doubleTap = {}

-- Seconds between the starts of the two taps within which they count as a pair.
doubleTap.WINDOW = 0.5

export type DoubleTap = {
  down: boolean,
  -- Seconds since an unpaired tap started, or nil when the next tap is a first one.
  sinceTap: number?,
}

-- The button counts as held at first, so one held since before the grab is not a tap.
function doubleTap.new(): DoubleTap
  return { down = true, sinceTap = nil }
end

-- Advances the gesture by a frame and answers whether the second tap started on this frame. While the binding does not
-- apply, the button is followed without counting, so a tap from that time never pairs with one after it.
function doubleTap.step(state: DoubleTap, down: boolean, applies: boolean, dt: number): boolean
  local tapped = down and not state.down
  state.down = down
  if not applies then
    state.sinceTap = nil
    return false
  end
  local before = state.sinceTap
  local since = if before then before + dt else nil
  if not tapped then
    state.sinceTap = since
    return false
  elseif since and since < doubleTap.WINDOW then
    state.sinceTap = nil
    return true
  end
  state.sinceTap = 0
  return false
end

return doubleTap
