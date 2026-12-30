-- Tells a controller that the user put down from one that they hold. A hand is never as still as a table, so a controller
-- that stays within small bounds for a while with none of its controls touched is at rest. It wakes on a larger movement
-- than those bounds, so tracking noise and a knock on the table do not wake it, or on a touched control.

local rest = {}

export type Settings = {
  read enabled: boolean,
  read after: number,
  read stillDistance: number,
  read stillAngle: number,
  read wakeDistance: number,
  read wakeAngle: number,
}

export type Aim = { read origin: vector, read direction: vector }

export type State = {
  resting: boolean,
  -- Where the controller has stayed, and for how many seconds. A tracking loss keeps both, because the runtime can lose
  -- and find a controller that nobody moves.
  anchor: Aim?,
  still: number,
}

function rest.new(): State
  return { resting = false, anchor = nil, still = 0 }
end

local function within(anchor: Aim, aim: Aim, distance: number, angle: number): boolean
  local turned = math.atan2(
    vector.magnitude(vector.cross(anchor.direction, aim.direction)),
    vector.dot(anchor.direction, aim.direction)
  )
  return vector.magnitude(aim.origin - anchor.origin) <= distance and turned <= angle
end

-- Advances by one tracked sample, and answers whether the controller is at rest. `touched` is whether one of its
-- controls is in use or its ray drives a session.
function rest.update(state: State, settings: Settings, aim: Aim, touched: boolean, dt: number): boolean
  local anchor = state.anchor
  local distance = if state.resting then settings.wakeDistance else settings.stillDistance
  local angle = if state.resting then settings.wakeAngle else settings.stillAngle
  if not settings.enabled or touched or not anchor or not within(anchor, aim, distance, angle) then
    state.resting, state.still = false, 0
    state.anchor = { origin = aim.origin, direction = aim.direction }
  elseif not state.resting then
    state.still += dt
    state.resting = state.still >= settings.after
  end
  return state.resting
end

return rest
