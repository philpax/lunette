-- Decides, from the events of the physical keyboard and mouse, which belong to lunette: the chords that plugins bind, the
-- leader and what follows it, and the mouse gestures that mechanisms execute.
--
-- The leader arms the broker for the next chord or mouse gesture, as if the lunette modifier were held for it. A pressed
-- modifier that may begin a lunette chord is withheld. A lunette chord or gesture spends it, a release alone forwards it
-- as a tap, and any other key or gesture lets it go, because physical delivery presses the modifiers that the user holds
-- before what follows them.
local lunette = require '@lunette'
local frame = require '@lunette-contracts/frame'
local contract = require '@lunette-contracts/bindings'

local broker = {}

export type Held = { [lunette.ModifierName]: boolean }

-- A binding that a press matched: its id, whether its repeats run it again, and how to run it for the press.
export type Match = { read id: string, read repeats: boolean, read run: () -> () }

export type Hooks = {
  -- Whether the press is the leader, with exactly the leader's modifiers.
  read isLeader: (KeyCode, Held) -> boolean,
  -- Whether a plugin spends this press of the leader itself, such as to end a mode, so that it arms nothing.
  read spendsLeader: () -> boolean,
  -- Whether the leader, or a chord or a mouse gesture that lunette takes now, could follow while these are held.
  read couldMatch: (Held) -> boolean,
  -- Whose the keys are now, or nil while a target takes what no binding does.
  read claimed: () -> contract.Claim?,
  -- Runs when a key other than a modifier reaches no target because the keys are lunette's.
  read swallowed: () -> (),
  -- The binding that the press runs with these modifiers, or nil. While the broker is armed, the keys and the mouse that
  -- the host desktop has otherwise match too.
  read matchKey: (frame.HostKeyEvent, Held, boolean) -> Match?,
  read matchMouse: (contract.MouseControl, Held, boolean) -> boolean,
  -- Sends a withheld modifier press on to delivery.
  read forward: (frame.HostKeyEvent) -> (),
  -- Whether the mouse drives a live manipulation, as a burst of wheel steps does until it commits.
  read driving: () -> boolean,
  -- Runs when the armed state changes.
  read armed: (boolean) -> (),
}

-- A modifier press that delivery has not received. A spent one was part of a lunette chord or gesture, so its release
-- forwards nothing.
type Withheld = { read event: frame.HostKeyEvent, spent: boolean }

export type State = {
  -- The lunette modifier, which an armed chord or gesture counts as held.
  read modifier: lunette.ModifierName,
  withheld: { Withheld },
  armed: boolean,
  -- The leader's key while it stays held from the press that armed the broker, which keeps it armed, and whether a chord
  -- or a gesture has used it since.
  leader: KeyCode?,
  used: boolean,
  -- Seconds left for another press of a binding that repeats.
  remaining: number?,
  -- The armed mouse gesture in progress: a press until its release, or a burst of the wheel.
  gesture: { read button: number?, released: boolean }?,
  -- The key of the chord that last ran while it stays held, and its binding's id when its repeats run it again.
  bound: { read key: KeyCode, read repeating: string? }?,
  -- The buttons whose press the broker swallowed, whose releases it swallows too.
  swallowed: { [number]: boolean },
}

-- How long a binding that repeats keeps the broker armed after each use, in seconds.
broker.REPEAT_INTERVAL = 1

local MODIFIER_OF: { [string]: lunette.ModifierName } = {
  lctrl = 'control',
  rctrl = 'control',
  lalt = 'alt',
  lgui = 'logo',
  rgui = 'logo',
  lshift = 'shift',
  rshift = 'shift',
}

-- The modifiers whose tap does something in many applications and window managers, such as opening a menu, so a chord
-- withholds its press. A Ctrl or a Shift reaches delivery at once unless it follows a withheld one, because it does
-- nothing alone and an application may read it as input of its own.
local TAPS: { [lunette.ModifierName]: boolean } = { logo = true, alt = true }

local KEYS_OF: { [lunette.ModifierName]: { KeyCode } } = {
  control = { 'lctrl', 'rctrl' },
  alt = { 'lalt' },
  logo = { 'lgui', 'rgui' },
  shift = { 'lshift', 'rshift' },
}

local BUTTONS: { [number]: contract.MouseControl } = { 'primary', 'secondary', 'middle' }

function broker.new(modifier: lunette.ModifierName): State
  return {
    modifier = modifier,
    withheld = {},
    armed = false,
    leader = nil,
    used = false,
    remaining = nil,
    gesture = nil,
    bound = nil,
    swallowed = {},
  }
end

-- The chord modifier that a key changes, or nil for any other key.
function broker.modifierOf(key: string): lunette.ModifierName?
  return MODIFIER_OF[key]
end

-- The chord modifiers held now, from the key state.
function broker.held(isDown: (KeyCode) -> boolean): Held
  local held: Held = {}
  for name, keys in KEYS_OF do
    for _, key in keys do
      if isDown(key) then
        held[name] = true
        break
      end
    end
  end
  return held
end

-- The modifiers that a lunette chord or gesture counts as held: the ones held, and the lunette modifier while armed.
function broker.effective(state: State, held: Held): Held
  if not state.armed or held[state.modifier] == true then
    return held
  end
  local result = table.clone(held)
  result[state.modifier] = true
  return result
end

local function spend(state: State): ()
  for _, entry in state.withheld do
    entry.spent = true
  end
end

local function arm(state: State, key: KeyCode, hooks: Hooks): ()
  state.armed, state.leader, state.used = true, key, false
  hooks.armed(true)
end

function broker.disarm(state: State, hooks: Hooks): ()
  state.leader, state.used, state.remaining, state.gesture = nil, false, nil, nil
  if state.armed then
    state.armed = false
    hooks.armed(false)
  end
end

-- Disarms after a use, unless the held leader, a binding that repeats, or a mouse gesture keeps the broker armed.
local function used(state: State, hooks: Hooks): ()
  state.used = true
  if state.leader == nil and state.remaining == nil and state.gesture == nil then
    broker.disarm(state, hooks)
  end
end

local function run(state: State, key: KeyCode, match: Match, hooks: Hooks): ()
  state.bound = { key = key, repeating = if match.repeats then match.id else nil }
  if state.armed then
    state.remaining = if match.repeats then broker.REPEAT_INTERVAL else nil
    used(state, hooks)
  end
  match.run()
end

-- Leaves a key that nothing here takes to its target, or swallows it while the keys are lunette's. Answers whether the
-- broker consumes the key.
local function unbound(state: State, hooks: Hooks): boolean
  if hooks.claimed() == 'lunette' then
    spend(state)
    hooks.swallowed()
    return true
  end
  state.withheld = {}
  return false
end

local function armedKey(state: State, event: frame.HostKeyEvent, held: Held, hooks: Hooks): boolean
  if hooks.isLeader(event.key, held) then
    -- The leader pressed twice goes to the focused target, with the modifiers that the user holds for it.
    broker.disarm(state, hooks)
    return unbound(state, hooks)
  elseif event.key == 'escape' then
    broker.disarm(state, hooks)
    return true
  end
  local match = hooks.matchKey(event, broker.effective(state, held), true)
  if match then
    run(state, event.key, match, hooks)
  else
    state.remaining = nil
    used(state, hooks)
  end
  return true
end

-- Takes a key press or repeat, with the chord modifiers held, and answers whether the broker consumes it.
function broker.key(state: State, event: frame.HostKeyEvent, held: Held, hooks: Hooks): boolean
  local key = event.key
  if event.isRepeat then
    -- The frame sends a consumed key's repeats to the broker alone, and a repeat of any other key is not a press.
    local bound = state.bound
    if not bound or bound.key ~= key then
      return false
    end
    local armed = state.armed
    local match = if bound.repeating then hooks.matchKey(event, broker.effective(state, held), armed) else nil
    if match and match.id == bound.repeating then
      if armed then
        state.remaining = broker.REPEAT_INTERVAL
      end
      match.run()
    end
    return true
  end
  state.bound = nil
  local modifier = MODIFIER_OF[key]
  if modifier then
    local holding = table.clone(held)
    holding[modifier] = true
    if state.armed or hooks.claimed() == 'lunette' then
      table.insert(state.withheld, { event = event, spent = true })
      return true
    elseif (#state.withheld > 0 or TAPS[modifier] == true) and hooks.couldMatch(holding) then
      table.insert(state.withheld, { event = event, spent = false })
      return true
    end
    state.withheld = {}
    return false
  end
  if state.armed then
    return armedKey(state, event, held, hooks)
  end
  if hooks.isLeader(key, held) then
    spend(state)
    if not hooks.spendsLeader() then
      arm(state, key, hooks)
    end
    return true
  end
  local match = hooks.matchKey(event, held, false)
  if match then
    spend(state)
    run(state, key, match, hooks)
    return true
  end
  return unbound(state, hooks)
end

-- Forgets everything that waits for more input, as when a source ends: the keys and buttons that follow belong to
-- whatever takes the devices next, and nothing withheld was meant for the target.
function broker.reset(state: State, hooks: Hooks): ()
  state.withheld, state.swallowed, state.bound = {}, {}, nil
  broker.disarm(state, hooks)
end

-- Takes a key release, before delivery hears it. A withheld modifier released alone was a tap, so delivery receives the
-- presses withheld so far, in order, unless the keys are lunette's by then.
function broker.release(state: State, event: frame.HostKeyRelease, hooks: Hooks): ()
  local bound = state.bound
  if bound and bound.key == event.key then
    state.bound = nil
  end
  if event.ended then
    broker.reset(state, hooks)
    return
  end
  if state.leader == event.key then
    state.leader = nil
    if state.used then
      used(state, hooks)
    end
  end
  for index, entry in state.withheld do
    if entry.event.key == event.key then
      if entry.spent or hooks.claimed() == 'lunette' then
        table.remove(state.withheld, index)
        return
      end
      local tapped = state.withheld
      state.withheld = {}
      for _, waiting in tapped do
        if waiting.spent then
          table.insert(state.withheld, waiting)
        else
          hooks.forward(waiting.event)
        end
      end
      return
    end
  end
end

-- Takes a mouse event, and answers whether the broker swallows it: a press or a wheel step that no lunette gesture takes
-- while armed, and the release of a swallowed press.
function broker.mouse(state: State, event: frame.HostMouseEvent, held: Held, hooks: Hooks): boolean
  if event.kind == 'move' then
    return false
  elseif event.kind == 'release' then
    local gesture = state.gesture
    if gesture and gesture.button == event.button then
      gesture.released = true
    end
    local swallowed = state.swallowed[event.button] == true
    state.swallowed[event.button] = nil
    return swallowed
  end
  local gesture = state.gesture
  if gesture and gesture.button and not gesture.released then
    -- The wheel and the other buttons belong to the gesture that a button holds.
    return false
  end
  local button = if event.kind == 'press' then event.button else nil
  local control: contract.MouseControl? = if button then BUTTONS[button] else 'wheel'
  local taken = control ~= nil and hooks.matchMouse(control, broker.effective(state, held), state.armed)
  if not state.armed then
    if taken then
      spend(state)
    else
      state.withheld = {}
    end
    return false
  end
  spend(state)
  if taken then
    state.remaining, state.used = nil, true
    state.gesture = { button = button, released = false }
    return false
  end
  if button then
    state.swallowed[button] = true
  end
  state.remaining, state.gesture = nil, nil
  used(state, hooks)
  return true
end

-- Advances the armed state by seconds, once the frame's pointing has seen its mouse events: a released press and a burst
-- of the wheel that has committed end their gesture, and the time for another repeat runs out.
function broker.settle(state: State, dt: number, hooks: Hooks): ()
  if not state.armed then
    return
  end
  local gesture = state.gesture
  local remaining = state.remaining
  if gesture and (gesture.released or (gesture.button == nil and not hooks.driving())) then
    state.gesture = nil
    used(state, hooks)
  elseif remaining then
    state.remaining = if remaining > dt then remaining - dt else nil
    if state.remaining == nil then
      used(state, hooks)
    end
  end
end

return broker
