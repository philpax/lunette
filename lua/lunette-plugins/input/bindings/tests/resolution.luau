-- Covers input identity, the conflict rules, reservation, and shadowing as pure decisions over registrations in desktop
-- composition order.
local testing = require '@testing'
local expect = testing.expect
local contract = require '@lunette-contracts/bindings'
local identity = require '../private/identity'
local resolution = require '../private/resolution'

local test = testing.suite()

type Options = {
  availability: contract.Availability?,
  recovery: boolean?,
}

local function method(name: contract.Method, inputs: { contract.Input }): identity.Method
  return assert(identity.method({ inputs = inputs }, name, 'logo'))
end

local function candidate(
  id: string,
  context: contract.Context,
  methods: { [contract.Method]: { contract.Input } },
  options: Options?
): resolution.Candidate
  local normal: { [contract.Method]: identity.Method } = {}
  for name, inputs in methods do
    normal[name] = method(name, inputs)
  end
  local entry = string.match(id, '^(.-)%.') or id
  return {
    id = id,
    entry = entry,
    context = context,
    availability = options and options.availability,
    methods = normal,
    broker = false,
    recovery = options ~= nil and options.recovery == true,
  }
end

local function key(
  controls: { KeyCode },
  modifiers: { contract.Modifier }?,
  gestures: { contract.Gesture }?
): contract.Input
  return { kind = 'key', controls = controls, modifiers = modifiers, gestures = gestures }
end

-- The reserved inputs as the provider holds them, with a capture toggle and a safe mode reload as the native layer
-- would report them.
local function reservations(): { resolution.Reserved }
  return {
    {
      id = 'the default appearance binding',
      where = 'every-context',
      method = 'controllers',
      input = method('controllers', { contract.DEFAULT_APPEARANCE }).inputs[1],
    },
    {
      id = 'native/capture.toggle',
      where = 'every-context',
      method = 'keyboardMouse',
      input = method('keyboardMouse', { key { 'rctrl' } }).inputs[1],
    },
    {
      id = 'native/safe-mode.reload',
      where = 'safe-mode',
      method = 'keyboardMouse',
      input = method('keyboardMouse', { key { 'f5' } }).inputs[1],
    },
  }
end

local function outcome(candidates: { resolution.Candidate }, index: number): string | false
  return resolution.resolve(candidates, reservations())[index]
end

test('two inputs are one input only when control, gesture, modifiers, and surface class all overlap', function()
  local tab = method('keyboardMouse', { key { 'tab' } }).inputs[1]
  local shiftTab = method('keyboardMouse', { key({ 'tab' }, { 'shift' }) }).inputs[1]
  local heldShift = method('keyboardMouse', { key({ 'lshift', 'rshift' }, nil, { 'hold' }) }).inputs[1]
  local tapShift = method('keyboardMouse', { key { 'lshift' } }).inputs[1]
  expect.falsy(identity.overlaps(tab, shiftTab), 'another modifier set is another input')
  expect.falsy(identity.overlaps(heldShift, shiftTab), 'a held modifier and a chord with it use different controls')
  expect.falsy(identity.overlaps(heldShift, tapShift), 'a hold and a tap of one key are different gestures')
  local onContent = method('keyboardMouse', { { kind = 'mouse', controls = { 'primary' }, surfaces = { 'content' } } })
  local onTitlebar =
    method('keyboardMouse', { { kind = 'mouse', controls = { 'primary' }, surfaces = { 'titlebar' } } })
  local anywhere = method('keyboardMouse', { { kind = 'mouse', controls = { 'primary', 'secondary' } } })
  expect.falsy(identity.overlaps(onContent.inputs[1], onTitlebar.inputs[1]), 'separate surface classes')
  expect.truthy(identity.overlaps(onContent.inputs[1], anywhere.inputs[1]), 'no surface class covers every class')
  local short =
    method('controllers', { { kind = 'controller', controls = { 'grip' }, gestures = { 'hold' }, hold = 1 } })
  local long =
    method('controllers', { { kind = 'controller', controls = { 'grip' }, gestures = { 'hold' }, hold = 2 } })
  local leftOnly =
    method('controllers', { { kind = 'controller', controls = { 'grip' }, hands = { 'left' }, gestures = { 'hold' } } })
  local rightOnly = method(
    'controllers',
    { { kind = 'controller', controls = { 'grip' }, hands = { 'right' }, gestures = { 'hold' } } }
  )
  expect.truthy(identity.overlaps(short.inputs[1], long.inputs[1]), 'holds of different durations overlap')
  expect.falsy(identity.overlaps(leftOnly.inputs[1], rightOnly.inputs[1]), 'separate hands')
  expect.truthy(identity.overlaps(leftOnly.inputs[1], long.inputs[1]), 'no hand list covers both hands')
  local lunetteChord = method('keyboardMouse', { key({ 'g' }, { 'lunette' }) }).inputs[1]
  local superChord = method('keyboardMouse', { key({ 'g' }, { 'logo' }) }).inputs[1]
  expect.truthy(identity.overlaps(lunetteChord, superChord), 'the lunette modifier resolves to its setting')
  expect.equal(identity.describe { lunetteChord }, 'Super+G', 'a chord names its modifiers and key')
end)

test('a conflict in one context refuses the later entry, and other contexts or inputs do not conflict', function()
  local candidates = {
    candidate('early.toggle', 'always', { keyboardMouse = { key({ 'g' }, { 'logo' }) } }),
    candidate('late.toggle', 'always', { keyboardMouse = { key({ 'g' }, { 'lunette' }) } }),
    candidate('late.other', 'always', { keyboardMouse = { key({ 'g' }, { 'logo', 'shift' }) } }),
    candidate('late.selected', 'selection', { keyboardMouse = { key({ 'g' }, { 'logo' }) } }),
    candidate('early.again', 'always', { keyboardMouse = { key({ 'h', 'g' }, { 'logo' }) } }),
  }
  local outcomes = resolution.resolve(candidates, reservations())
  expect.equal(outcomes[1], false, 'the earlier entry holds its chord')
  expect.equal(
    outcomes[2],
    'it conflicts with early.toggle, which an earlier entry in desktop composition registered',
    'the later entry is refused'
  )
  expect.equal(outcomes[3], false, 'another modifier set is not a conflict')
  expect.equal(outcomes[4], false, 'another context is not a conflict')
  expect.equal(
    outcomes[5],
    'it conflicts with early.toggle, which the same entry registered first',
    'an entry conflicts with itself in registration order'
  )
  local reordered = resolution.resolve({ candidates[2], candidates[1] }, reservations())
  expect.equal(reordered[1], false, 'whichever comes first in composition order wins')
end)

test('reserved inputs refuse every overlapping binding where the reservation applies, and only those', function()
  local controllers = {
    {
      kind = 'controller',
      controls = { 'thumbstick-press' },
      hands = { 'left' },
      gestures = { 'hold' },
      hold = 3,
    } :: contract.Input,
  }
  expect.equal(
    outcome({ candidate('grab.hold', 'grab', { controllers = controllers }) }, 1),
    'its input overlaps the reserved input of the default appearance binding',
    'default appearance is reserved in every context, whatever the hold'
  )
  local tap = {
    { kind = 'controller', controls = { 'thumbstick-press' }, gestures = { 'tap' } } :: contract.Input,
  }
  expect.equal(
    outcome({ candidate('a.tap', 'always', { controllers = tap }) }, 1),
    false,
    'a tap is not the reserved hold'
  )
  expect.equal(
    outcome({ candidate('a.toggle', 'selection', { keyboardMouse = { key { 'rctrl' } } }) }, 1),
    'its input overlaps the reserved input of native/capture.toggle',
    'the capture toggle is reserved in every context'
  )
  expect.equal(
    outcome({ candidate('a.hold', 'always', { keyboardMouse = { key({ 'rctrl' }, nil, { 'hold' }) } }) }, 1),
    false,
    'a hold of the toggle key is another gesture'
  )
  expect.equal(
    outcome({ candidate('a.reload', 'always', { keyboardMouse = { key { 'f5' } } }) }, 1),
    false,
    'safe mode reservations leave bindings outside safe mode alone'
  )
  expect.equal(
    outcome(
      { candidate('a.reload', 'always', { keyboardMouse = { key { 'f5' } } }, { availability = 'safe-mode' }) },
      1
    ),
    'its input overlaps the reserved input of native/safe-mode.reload',
    'safe mode reservations apply within safe mode'
  )
end)

test('a recovery binding holds its reserved input, and a recovery claim on another input is refused', function()
  local claim = candidate('ui-host.default-appearance', 'always', {
    controllers = { contract.DEFAULT_APPEARANCE },
  }, { recovery = true })
  local rival = candidate('early.appearance', 'always', {
    controllers = { contract.DEFAULT_APPEARANCE },
  })
  local outcomes = resolution.resolve({ rival, claim }, reservations())
  expect.equal(outcomes[1], 'its input overlaps the reserved input of the default appearance binding', 'the rival')
  expect.equal(outcomes[2], false, 'the recovery binding, though a later entry')
  local stray = candidate('a.recovery', 'always', { keyboardMouse = { key { 'f9' } } }, { recovery = true })
  expect.equal(
    outcome({ stray }, 1),
    'it claims a recovery input that no reservation holds',
    'a recovery claim needs a reservation'
  )
end)

test('mirror passthrough holds only the binding that ends it', function()
  local ending =
    candidate('pointer.end', 'mirror-passthrough', { keyboardMouse = { key({ 'escape' }, { 'logo', 'shift' }) } })
  local other = candidate('late.other', 'mirror-passthrough', { keyboardMouse = { key { 'f1' } } })
  local outcomes = resolution.resolve({ ending, other }, reservations())
  expect.equal(outcomes[1], false, 'the first binding of the context')
  expect.equal(outcomes[2], 'mirror passthrough holds only the binding that ends it, pointer.end', 'any other')
end)

test('simulator bindings conflict with bindings that exist everywhere', function()
  local everywhere = candidate('early.move', 'always', { keyboardMouse = { key({ 'w' }, nil, { 'hold' }) } })
  local simulated = candidate('late.move', 'always', {
    keyboardMouse = { key({ 'w' }, nil, { 'hold' }) },
  }, { availability = 'simulator' })
  local safe = candidate('safe.move', 'always', {
    keyboardMouse = { key({ 'w' }, nil, { 'hold' }) },
  }, { availability = 'safe-mode' })
  local outcomes = resolution.resolve({ everywhere, simulated, safe }, {})
  expect.truthy(outcomes[2], 'a simulator binding meets one that exists everywhere')
  local apart = resolution.resolve({ simulated, safe }, {})
  expect.equal(apart[2], false, 'simulator and safe mode bindings never exist together')
end)

test('a binding of a more specific active context shadows the same input of a less specific one', function()
  local candidates = {
    candidate('pointer.scroll', 'always', {
      keyboardMouse = { { kind = 'mouse', controls = { 'wheel' }, surfaces = { 'content' } } },
      controllers = { { kind = 'controller', controls = { 'trigger' } } },
    }),
    candidate('carry.depth', 'payload', { keyboardMouse = { { kind = 'mouse', controls = { 'wheel' } } } }),
    candidate('pointer.depth', 'grab', { keyboardMouse = { { kind = 'mouse', controls = { 'wheel' } } } }),
    candidate('pointer.end', 'mirror-passthrough', { keyboardMouse = { key({ 'escape' }, { 'logo' }) } }),
  }
  local outcomes = resolution.resolve(candidates, {})
  local active: { [string]: { [string]: boolean } } = {}
  local state: resolution.State = {
    active = function(name: contract.Context, method: contract.Method): boolean
      return name == 'always' or (active[name] ~= nil and active[name][method] == true)
    end,
    available = function(availability: contract.Availability?): boolean
      return availability == nil
    end,
  }
  expect.falsy(resolution.shadowed(candidates, outcomes, 1, 'keyboardMouse', state), 'no specific context is active')
  active.payload = { controllers = true }
  expect.falsy(
    resolution.shadowed(candidates, outcomes, 1, 'keyboardMouse', state),
    'a context active for another input method'
  )
  active.payload = { keyboardMouse = true }
  expect.truthy(resolution.shadowed(candidates, outcomes, 1, 'keyboardMouse', state), 'carrying a payload')
  expect.falsy(resolution.shadowed(candidates, outcomes, 1, 'controllers', state), 'another input method')
  active.payload = nil
  active.grab = { keyboardMouse = true }
  expect.falsy(
    resolution.shadowed(candidates, outcomes, 1, 'keyboardMouse', state),
    'an entry never shadows its own bindings'
  )
  active['mirror-passthrough'] = { keyboardMouse = true }
  expect.truthy(
    resolution.shadowed(candidates, outcomes, 1, 'keyboardMouse', state),
    'mirror passthrough shadows every mouse and keyboard binding'
  )
  expect.falsy(
    resolution.shadowed(candidates, outcomes, 1, 'controllers', state),
    'controllers keep their bindings during mirror passthrough'
  )
  expect.falsy(
    resolution.shadowed(candidates, outcomes, 4, 'keyboardMouse', state),
    'the binding that ends mirror passthrough'
  )
end)

test('a binding shadows every gesture on its control and hand, while conflicts compare gestures', function()
  local function face(hands: { contract.Hand }?, gestures: { contract.Gesture }): contract.Input
    return { kind = 'controller', controls = { 'upper-face' }, hands = hands, gestures = gestures }
  end
  local candidates = {
    candidate('actions.hide', 'always', { controllers = { face({ 'left' }, { 'double-tap' }) } }),
    candidate('snapping.increment', 'session', { controllers = { face(nil, { 'hold' }) } }),
    candidate('other.right', 'grab', { controllers = { face({ 'right' }, { 'hold' }) } }),
    candidate('other.left', 'always', { controllers = { face({ 'left' }, { 'hold' }) } }),
  }
  local outcomes = resolution.resolve(candidates, {})
  expect.equal(outcomes[4], false, 'a hold and a double-tap of one control in one context do not conflict')
  local session, grab = false, false
  local state: resolution.State = {
    active = function(name: contract.Context, method: contract.Method): boolean
      return name == 'always'
        or (method == 'controllers' and ((name == 'session' and session) or (name == 'grab' and grab)))
    end,
    available = function(availability: contract.Availability?): boolean
      return availability == nil
    end,
  }
  expect.falsy(resolution.shadowed(candidates, outcomes, 1, 'controllers', state), 'no session is live')
  grab = true
  expect.falsy(resolution.shadowed(candidates, outcomes, 1, 'controllers', state), 'a hold of the other hand')
  session = true
  expect.truthy(
    resolution.shadowed(candidates, outcomes, 1, 'controllers', state),
    'a session hold of either hand shadows the double-tap'
  )
  expect.truthy(resolution.live(candidates, outcomes, 2, 'controllers', state), 'the hold is live during the session')
  expect.falsy(resolution.live(candidates, outcomes, 2, 'keyboardMouse', state), 'but not for another input method')
  session = false
  expect.falsy(resolution.live(candidates, outcomes, 2, 'controllers', state), 'nor once the session ends')
end)

test('a key press matches the bound chord of the most specific active context', function()
  local candidates = {
    candidate('a.always', 'always', { keyboardMouse = { key({ 'g' }, { 'logo' }) } }),
    candidate('b.selected', 'selection', { keyboardMouse = { key({ 'g' }, { 'logo' }) } }),
  }
  local outcomes = resolution.resolve(candidates, {})
  local selected = false
  local state: resolution.State = {
    active = function(name: contract.Context, method: contract.Method): boolean
      return name == 'always' or (name == 'selection' and selected and method == 'keyboardMouse')
    end,
    available = function(availability: contract.Availability?): boolean
      return availability == nil
    end,
  }
  expect.equal(resolution.matchKey(candidates, outcomes, 'g', 'logo', state), 1, 'without a selection')
  selected = true
  expect.equal(resolution.matchKey(candidates, outcomes, 'g', 'logo', state), 2, 'with a selection')
  expect.equal(resolution.matchKey(candidates, outcomes, 'g', '', state), nil, 'without the modifier')
end)

return test
