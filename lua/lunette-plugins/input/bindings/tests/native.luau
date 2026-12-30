-- Covers the native bindings that the native API reports: their listing beside the plugin registrations, their
-- reservations, chords of other shapes, and a native binding that the bindings vocabulary cannot express.
local testing = require '@testing'
local expect = testing.expect
local adapter = require '@lunette-plugin/adapter'
local contract = require '@lunette-contracts/bindings'

local test = testing.suite()

type Seen = { service: contract.Service?, registered: { [string]: contract.Registration } }

-- A plugin that registers the specs and keeps the service and its registrations.
local function registrant(specs: { contract.Spec }, into: Seen): adapter.Definition<{}>
  return adapter.define {
    name = 'hotkeys',
    requires = { contract.capability },
    init = function(context: adapter.Context)
      local service = context:require(contract.capability)
      into.service = service
      for _, spec in specs do
        local registration = service:register(context, spec)
        into.registered[registration.id] = registration
      end
    end,
  }
end

local function key(name: string, control: KeyCode, modifiers: { contract.Modifier }?): contract.Spec
  return {
    name = name,
    title = 'Test',
    description = 'A test key.',
    context = 'always',
    keyboardMouse = { inputs = { { kind = 'key', controls = { control }, modifiers = modifiers } } },
  }
end

local function find(service: contract.Service, id: string): contract.Listed
  for _, listed in service:list().bindings do
    if listed.id == id then
      return listed
    end
  end
  error('no binding ' .. id .. ' is listed', 2)
end

test(
  'inspection lists each native binding beside the registrations, reserved where the native layer reserves it',
  function()
    local session = testing.boot { 'frame', 'bindings' }
    local into: Seen = { service = nil, registered = {} }
    session:use(
      registrant({ key('toggle', 'escape', { 'logo', 'shift' }), key('escape', 'escape'), key('reload', 'f5') }, into)
    )
    local service = assert(into.service)
    local chord = find(service, 'native/capture.chord')
    expect.equal(chord.entry, 'native/capture', 'the pseudo-entry id')
    expect.equal(chord.name, 'chord', 'the name under it')
    expect.equal(chord.executor, 'native', 'the native layer executes it')
    expect.equal(chord.context, 'always', 'in every context')
    expect.equal(chord.reserved, 'every-context', 'and reserved in every context')
    expect.equal(assert(chord.keyboardMouse).label, 'Super+Shift+Escape', 'the configured chord')
    local reload = find(service, 'native/safe-mode.reload')
    expect.equal(reload.availability, 'safe-mode', 'the safe mode binding exists only in safe mode')
    expect.equal(reload.reserved, 'safe-mode', 'and is reserved there')
    expect.equal(assert(reload.keyboardMouse).label, 'F5', 'its key')
    local controllers = assert(reload.controllers)
    expect.equal(controllers.label, 'Hold both triggers for 2 seconds', 'its controller hold')
    local held = controllers.inputs[1]
    expect.truthy(held.kind == 'controller' and held.hold == 2, 'with the duration the native layer reports')
    expect.equal(service:inspect().state.native, 2, 'inspection counts both')
    expect.equal(
      find(service, 'hotkeys.toggle').refused,
      'its input overlaps the reserved input of native/capture.chord',
      'a plugin binding cannot take the capture chord'
    )
    expect.truthy(into.registered['hotkeys.escape']:accepted(), 'and its keys apart stay free')
    expect.truthy(into.registered['hotkeys.reload']:accepted(), 'the safe mode reservation applies only in safe mode')
    session:close()
  end
)

test('a chord of any shape reserves each key that can complete it, under one label', function()
  local shapes: { { keys: { KeyCode }, label: string, taken: contract.Spec, free: contract.Spec } } = {
    { keys = { 'scrolllock' }, label = 'Scroll Lock', taken = key('taken', 'scrolllock'), free = key('free', 'f9') },
    {
      keys = { 'f1', 'f2', 'lalt' },
      label = 'F1+F2+Alt',
      taken = key('taken', 'f2', { 'alt' }),
      free = key('free', 'f2'),
    },
    {
      keys = { 'lctrl', 'lalt' },
      label = 'Ctrl+Alt',
      taken = key('taken', 'rctrl', { 'alt' }),
      free = key('free', 'f9', { 'control', 'alt' }),
    },
  }
  for _, shape in shapes do
    local native = testing.native()
    native.events.capture.bindings[1].keys = shape.keys
    local session = testing.boot({ 'frame', 'bindings' }, { native = native })
    local into: Seen = { service = nil, registered = {} }
    session:use(registrant({ shape.taken, shape.free }, into))
    local listed = find(assert(into.service), 'native/capture.chord')
    expect.equal(assert(listed.keyboardMouse).label, shape.label)
    expect.falsy(into.registered['hotkeys.taken']:accepted(), shape.label .. ' is reserved')
    expect.truthy(into.registered['hotkeys.free']:accepted(), shape.label .. ' reserves nothing else')
    session:close()
  end
end)

test('a native binding that the bindings vocabulary cannot express stops the provider', function()
  local native = testing.native()
  native.events.capture.bindings[2].controllers = { button = 'a', hold = 2 }
  local session = testing.boot({ 'frame', 'bindings' }, { native = native })
  local instance = session.instances.bindings
  expect.truthy(
    string.find(
      assert(testing.diagnostic(session.runtime, instance)),
      'bindings: the native binding native/safe-mode.reload holds the controller button a, which names no role',
      1,
      true
    ),
    'the failure names the binding and the button'
  )
  expect.equal(#testing.takeReports(), 1, 'the provider reports the failure once')
  session:close()
end)

return test
