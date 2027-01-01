-- The depth axis: one tile for each notch of the mouse wheel, and one for each push of a thumbstick, which repeats while
-- the stick stays pushed. A positive step is towards the user, as a scroll towards the user is.
local depth = {}

export type Depth = {
  -- The part of a notch that a fine wheel has turned.
  notch: number,
  -- Which way the thumbstick is pushed, and the seconds until it repeats.
  push: number,
  wait: number,
  -- Whether the thumbstick was pushed since the last update.
  seen: boolean,
}

-- The deflection that counts as a push, and the seconds before the first repeat and between repeats.
local PUSHED = 0.5
local FIRST, REPEAT = 0.45, 0.22

function depth.new(): Depth
  return { notch = 0, push = 0, wait = 0, seen = false }
end

-- Answers the steps of a scroll in notches, positive away from the user.
function depth.wheel(state: Depth, notches: number): number
  if state.notch * notches < 0 then
    state.notch = 0
  end
  state.notch += notches
  local whole = if state.notch >= 0 then math.floor(state.notch + 1e-6) else math.ceil(state.notch - 1e-6)
  state.notch -= whole
  return -whole
end

-- Answers the step of a thumbstick deflected by `value` for `dt` seconds, positive away from the user.
function depth.stick(state: Depth, value: number, dt: number): number
  if math.abs(value) < PUSHED then
    return 0
  end
  state.seen = true
  local push = if value > 0 then 1 else -1
  if push ~= state.push then
    state.push, state.wait = push, FIRST
    return -push
  end
  state.wait -= dt
  if state.wait > 0 then
    return 0
  end
  state.wait += REPEAT
  return -push
end

-- Forgets a push once an update passes without one, so the next push steps at once.
function depth.settle(state: Depth): ()
  if not state.seen then
    state.push = 0
  end
  state.seen = false
end

return depth
