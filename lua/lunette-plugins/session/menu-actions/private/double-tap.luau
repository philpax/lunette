-- The gesture that hides and shows panels: two taps of the left controller's upper face button, as in WayVR. The
-- laser maps the face-button role to the controller's buttons.

local doubleTap = {}

-- Seconds between the starts of the two taps within which they count as a pair.
doubleTap.WINDOW = 0.5

export type DoubleTap = {
  down: boolean,
  -- Seconds since an unpaired tap started, or nil when the next tap is a first one.
  sinceTap: number?,
}

-- The button counts as held at first, so one held across a reload is not a tap.
function doubleTap.new(): DoubleTap
  return { down = true, sinceTap = nil }
end

-- Forgets an unpaired tap and follows the button without counting a tap, for a frame on which the binding does not
-- apply. Neither a tap before that time nor a press held across it pairs with a tap after it.
function doubleTap.reset(state: DoubleTap, down: boolean): ()
  state.down, state.sinceTap = down, nil
end

-- Advances the gesture by a frame and answers whether the second tap started on this frame.
function doubleTap.step(state: DoubleTap, down: boolean, dt: number): boolean
  local sinceTap = state.sinceTap
  if sinceTap then
    sinceTap += dt
  end
  local tapped = down and not state.down
  state.down = down
  if not tapped then
    state.sinceTap = sinceTap
    return false
  end
  if sinceTap and sinceTap < doubleTap.WINDOW then
    state.sinceTap = nil
    return true
  end
  state.sinceTap = 0
  return false
end

return doubleTap
