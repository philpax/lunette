local testing = require '@testing'
local menu = require '@lunette-contracts/menu'
local presentation = require '../private/presentation'
local expect = testing.expect
local test = testing.suite()

local ID = presentation.ACTION_ID
local ICONS = presentation.ICONS

type Environment = {
  native: testing.Native,
  session: testing.Session,
  menu: menu.Service,
}

-- Boots the menu and the capture plugin with no notifications provider, whose absence leaves the action working.
local function boot(setup: ((testing.Native) -> ())?): Environment
  local native = testing.native()
  if setup then
    setup(native)
  end
  local session = testing.boot({ 'frame', 'menu', 'desktop/capture' }, { native = native })
  return { native = native, session = session, menu = assert(session:observe(menu.capability).service) }
end

local function row(env: Environment): menu.Descriptor?
  for _, descriptor in env.menu:list() do
    if descriptor.id == ID then
      return descriptor
    end
  end
  return nil
end

local function requests(env: Environment): string
  return table.concat(env.native.events.capture.requests, ' ')
end

test('the action starts and ends capture, and shows each state', function()
  local env = boot()
  local action = assert(row(env), 'the plugin registers the toggle')
  expect.equal(action.label, 'Capture mouse and keyboard')
  expect.equal(action.selected, false, 'capture starts inactive')
  expect.equal(action.enabled, true)
  expect.equal(action.icon, ICONS.inactive)

  expect.equal(env.menu:invoke(ID).kind, 'invoked')
  expect.equal(requests(env), 'start', 'the action asks the native layer to start')
  env.native.changeCapture { change = 'pending', state = 'pending', source = 'evdev' }
  action = assert(row(env))
  expect.equal(action.selected, true, 'a waiting start is on')
  expect.equal(action.icon, ICONS.pending, 'and has its own icon')

  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  action = assert(row(env))
  expect.equal(action.selected, true)
  expect.equal(action.icon, ICONS.active)
  env.menu:invoke(ID)
  expect.equal(requests(env), 'start stop', 'the action ends active capture')

  env.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'request' }
  action = assert(row(env))
  expect.equal(action.selected, false)
  expect.equal(action.icon, ICONS.inactive)
  env.session:close()
end)

test('the action follows the native toggle and the automatic releases', function()
  local env = boot()
  env.native.changeCapture { change = 'pending', state = 'pending', source = 'evdev' }
  env.menu:invoke(ID)
  expect.equal(requests(env), 'stop', 'the action cancels a waiting start')
  env.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'request' }
  env.native.changeCapture { change = 'pending', state = 'pending', source = 'evdev' }
  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  expect.equal(assert(row(env)).selected, true, 'the toggle started capture without the action')
  env.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'stall' }
  expect.equal(assert(row(env)).selected, false, 'an automatic release turns the action off')
  env.native.changeCapture { change = 'refused', state = 'inactive', reason = 'hidden' }
  local action = assert(row(env))
  expect.equal(action.selected, false, 'a refused start leaves it off')
  expect.equal(action.enabled, true, 'and a later start may succeed')
  env.session:close()
end)

test('with the portal source, the action only ends capture and explains how it starts', function()
  local env = boot(function(native: testing.Native)
    native.events.capture.status.source = 'portal'
    native.events.capture.status.activation = 'barrier'
  end)
  local action = assert(row(env))
  expect.equal(action.enabled, false, 'the action cannot start portal capture')
  expect.equal(
    action.disabledReason,
    'Capture starts when the host pointer crosses the right edge of the rightmost screen.',
    'it says how capture starts'
  )
  expect.equal(env.menu:invoke(ID).kind, 'unavailable')
  expect.equal(requests(env), '', 'and asks for no start')

  env.native.changeCapture { change = 'started', state = 'active', source = 'portal' }
  action = assert(row(env))
  expect.equal(action.enabled, true, 'active portal capture can end from the menu')
  expect.equal(action.disabledReason, nil)
  expect.equal(action.selected, true)
  env.menu:invoke(ID)
  expect.equal(requests(env), 'stop')
  env.native.changeCapture { change = 'ended', state = 'inactive', source = 'portal', reason = 'request' }
  expect.equal(assert(row(env)).enabled, false, 'the explanation returns once capture ends')
  env.session:close()
end)

test('a host without a source reports why each source cannot capture', function()
  local env = boot(function(native: testing.Native)
    native.events.capture.status = {
      state = 'inactive',
      available = false,
      unavailable = {
        { source = 'evdev', reason = 'the event devices in /dev/input refuse read access' },
        { source = 'portal', reason = 'the portal backend does not implement InputCapture.' },
      },
    }
  end)
  local action = assert(row(env))
  expect.equal(action.enabled, false)
  expect.equal(
    action.disabledReason,
    'Capture is unavailable. Input devices: the event devices in /dev/input refuse read access. '
      .. 'Desktop portal: the portal backend does not implement InputCapture.',
    'each source with its reason, as one sentence each'
  )
  expect.equal(action.icon, ICONS.unavailable)
  env.session:close()
end)

test('the action waits for the native layer to open its sources, which no change reports', function()
  local env = boot(function(native: testing.Native)
    native.events.capture.status = { state = 'inactive', available = false, unavailable = {} }
  end)
  local action = assert(row(env))
  expect.equal(action.enabled, false)
  expect.equal(action.disabledReason, 'Capture is still opening its input sources.')
  env.native.events.capture.status =
    { state = 'inactive', source = 'evdev', activation = 'request', available = true, unavailable = {} }
  env.session:update(0.6)
  action = assert(row(env))
  expect.equal(action.enabled, true, 'the action reads the status again until the sources open')
  expect.equal(action.disabledReason, nil)
  env.session:close()
end)

test('disabling the plugin removes the action and leaves capture to the native layer', function()
  local env = boot()
  env.native.changeCapture { change = 'pending', state = 'pending', source = 'evdev' }
  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  env.session.instances['desktop/capture']:disable()
  expect.equal(row(env), nil, 'the action goes with the plugin')
  expect.equal(requests(env), '', 'stopping the plugin does not end capture')
  env.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'toggle' }
  env.session.instances['desktop/capture']:enable()
  local action = assert(row(env), 'enabling the plugin again registers the action')
  expect.equal(action.selected, false, 'in the state the native layer reports')
  env.session:close()
end)

return test
