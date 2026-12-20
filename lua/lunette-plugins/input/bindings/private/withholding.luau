-- Holds a pressed chord modifier back from delivery while a bound chord or a bound mouse gesture could still follow
-- it, and forwards it in its original order once the next key or gesture shows that it begins none, or once it is
-- released alone. A bound chord or gesture consumes its modifiers whole. The passthrough binding arms a state in which
-- the next chord or mouse gesture passes unchanged and no modifier is held back.
--
-- Releases are read from the frame's key state, which covers the desktop window and host input capture, at the next
-- update, a key press, or a mouse gesture, because the frame dispatches presses only. AltGr never takes part in a
-- chord, so it is held back only behind a withheld modifier, to keep the order, and goes with the chord that it was
-- held through.

local lunette = require '@lunette'
local frame = require '@lunette-contracts/frame'
local contract = require '@lunette-contracts/bindings'

local withholding = {}

export type Held = { [lunette.ModifierName]: boolean }

-- A broker binding that a press matched: its id, whether its repeats run it again, and how to run it for the press.
export type Match = { read id: string, read repeats: boolean, read run: () -> () }

export type Hooks = {
  -- Whether a live bound chord or mouse gesture could still match while these chord modifiers are held.
  read couldMatch: (Held) -> boolean,
  -- The broker binding that a press of the key with these chord modifiers runs, or nil when none matches.
  read matchKey: (frame.HostKeyEvent, Held) -> Match?,
  -- Whether a live mouse binding takes the control with exactly these chord modifiers.
  read matchMouse: (contract.MouseControl, Held) -> boolean,
  read forward: (frame.HostKeyEvent) -> (),
  read isDown: (KeyCode) -> boolean,
}

export type State = {
  -- Withheld key presses in press order.
  pending: { frame.HostKeyEvent },
  -- The passthrough binding ran, and the next chord or mouse gesture passes unchanged.
  armed: boolean,
  -- A mouse gesture that passthrough forwards is in progress: a press until its release, or a wheel turn until the
  -- frame's pointing ends.
  passing: ('press' | 'wheel')?,
  -- The source of the press that passthrough forwards, whose release ends it.
  passingSource: frame.InputSource?,
  -- The key that passthrough forwarded, whose repeats pass too.
  passed: KeyCode?,
  -- The key of the chord the broker last matched, whose repeats it consumes whatever modifiers remain held.
  bound: KeyCode?,
  -- The id of that chord's binding when its repeats run it again, which they do while it still matches.
  repeating: string?,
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
local ALTGR = 'ralt'

local KEYS_OF: { [lunette.ModifierName]: { KeyCode } } = {
  control = { 'lctrl', 'rctrl' },
  alt = { 'lalt' },
  logo = { 'lgui', 'rgui' },
  shift = { 'lshift', 'rshift' },
}

local BUTTONS: { [number]: contract.MouseControl } = { 'primary', 'secondary', 'middle' }

function withholding.new(): State
  return {
    pending = {},
    armed = false,
    passing = nil,
    passingSource = nil,
    passed = nil,
    bound = nil,
    repeating = nil,
  }
end

-- The chord modifier that a key changes, or nil for any other key.
function withholding.modifierOf(key: KeyCode): lunette.ModifierName?
  return MODIFIER_OF[key]
end

-- The chord modifiers held now, from the key state.
function withholding.held(isDown: (KeyCode) -> boolean): Held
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

function withholding.flush(state: State, hooks: Hooks): ()
  local events = state.pending
  state.pending = {}
  for _, event in events do
    hooks.forward(event)
  end
end

-- Forwards, in press order, each withheld press whose key is no longer held: it was pressed and released alone.
local function releaseStale(state: State, held: (frame.HostKeyEvent) -> boolean, hooks: Hooks): ()
  local kept: { frame.HostKeyEvent } = {}
  local released: { frame.HostKeyEvent } = {}
  for _, event in state.pending do
    if held(event) then
      kept[#kept + 1] = event
    else
      released[#released + 1] = event
    end
  end
  state.pending = kept
  for _, event in released do
    hooks.forward(event)
  end
end

local function hasAltGr(modifiers: { read [number]: lunette.ModifierName }): boolean
  for index = 1, #modifiers do
    if modifiers[index] == 'mod5' then
      return true
    end
  end
  return false
end

-- Answers whether the broker consumes the press, which it does for a withheld modifier and for a bound chord. A repeat
-- of a bound chord's key runs its binding again where the binding repeats and still matches the chord.
function withholding.key(state: State, event: frame.HostKeyEvent, held: Held, hooks: Hooks): boolean
  local key = event.key
  if event.isRepeat then
    for _, pending in state.pending do
      if pending.key == key then
        return true
      end
    end
    if state.passed == key then
      return false
    elseif state.bound ~= key then
      return false
    end
    local repeating = state.repeating
    local match = if repeating then hooks.matchKey(event, held) else nil
    if match and match.id == repeating then
      match.run()
    end
    return true
  end
  state.passed = nil
  state.bound = nil
  state.repeating = nil
  releaseStale(state, function(pending: frame.HostKeyEvent): boolean
    if pending.key == ALTGR then
      return hasAltGr(event.modifiers)
    end
    local modifier = MODIFIER_OF[pending.key]
    return modifier ~= nil and held[modifier] == true
  end, hooks)
  local modifier = MODIFIER_OF[key]
  if state.armed then
    if modifier or key == ALTGR then
      return false
    end
    state.armed = false
    state.passed = key
    withholding.flush(state, hooks)
    return false
  end
  if key == ALTGR then
    if #state.pending > 0 then
      table.insert(state.pending, event)
      return true
    end
    return false
  end
  if modifier then
    local holding = table.clone(held)
    holding[modifier] = true
    if hooks.couldMatch(holding) then
      table.insert(state.pending, event)
      return true
    end
    withholding.flush(state, hooks)
    return false
  end
  local match = hooks.matchKey(event, held)
  if match then
    state.pending = {}
    state.bound = key
    state.repeating = if match.repeats then match.id else nil
    match.run()
    return true
  end
  withholding.flush(state, hooks)
  return false
end

-- Follows a mouse event, which cannot be consumed: a gesture with withheld modifiers either consumes them, when a
-- mouse binding takes it, or forwards them first.
function withholding.mouse(state: State, event: frame.HostMouseEvent, hooks: Hooks): ()
  if event.kind == 'move' then
    return
  end
  if event.kind == 'release' then
    if state.passing == 'press' then
      state.passing, state.passingSource = nil, nil
    end
    return
  end
  releaseStale(state, function(pending: frame.HostKeyEvent): boolean
    return hooks.isDown(pending.key)
  end, hooks)
  if state.armed then
    state.armed = false
    state.passing = if event.kind == 'press' then 'press' else 'wheel'
    state.passingSource = if event.kind == 'press' then event.source else nil
    withholding.flush(state, hooks)
    return
  end
  if #state.pending == 0 then
    return
  end
  local control: contract.MouseControl? = if event.kind == 'wheel' then 'wheel' else BUTTONS[event.button]
  if control and hooks.matchMouse(control, withholding.held(hooks.isDown)) then
    state.pending = {}
  else
    withholding.flush(state, hooks)
  end
end

-- Forwards each withheld modifier released alone since the last event, and every withheld press once no live binding
-- could still match, such as after the context of the bindings it waited for ends.
function withholding.update(state: State, hooks: Hooks): ()
  releaseStale(state, function(pending: frame.HostKeyEvent): boolean
    return hooks.isDown(pending.key)
  end, hooks)
  if #state.pending == 0 then
    return
  end
  local held = withholding.held(hooks.isDown)
  for _, pending in state.pending do
    local modifier = MODIFIER_OF[pending.key]
    if modifier then
      held[modifier] = true
    end
  end
  if next(held) == nil or not hooks.couldMatch(held) then
    withholding.flush(state, hooks)
  end
end

-- Ends a wheel turn that passthrough forwarded, once the frame's pointing has seen it.
function withholding.settle(state: State): ()
  if state.passing == 'wheel' then
    state.passing = nil
  end
end

-- The source stopped reaching lunette, so a forwarded press from it has no release to come and ends now.
function withholding.sourceEnded(state: State, source: frame.InputSource): ()
  if state.passing == 'press' and state.passingSource == source then
    state.passing, state.passingSource = nil, nil
  end
end

function withholding.arm(state: State): ()
  state.armed = true
end

return withholding
