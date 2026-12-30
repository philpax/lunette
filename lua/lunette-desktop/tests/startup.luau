-- The shipped configuration starts on load, and a reload into another configuration releases its resources.
local testing = require '@testing'
local expect = testing.expect
local vrUi = require '@testing/vr-ui'
local generations = require './support/generations'

local test = testing.suite()

test('the shipped configuration starts on load and reloads into another configuration', function()
  local native = testing.native()
  local events, emit, newWindow = native.events, native.emit, native.newWindow
  local hands = vrUi.hands(native)
  testing.host.useConfiguration 'etc/xdg/lunette'

  -- The configuration's definitions are inert until LÖVR loads it.
  require 'main'
  expect.equal(#events.spawned + #events.claims + #events.seats + events.reads, 0, 'requiring main starts nothing')
  for name in pairs(events.subscriptions) do
    expect.equal(native.subscriptionCount(name), 0, 'a subscription before load: ' .. name)
  end
  for _, name in ipairs { 'load', 'update', 'draw', 'quit', 'keypressed', 'textinput' } do
    expect.equal(type(lovr[name]), 'function', 'the bound callback ' .. name)
  end

  lovr.load()
  expect.equal(events.reads, 1, 'the saved arrangement is read once')
  events.windows = { newWindow(1), newWindow(2, 'firefox') }
  for _, window in ipairs(events.windows) do
    emit('onWindowOpened', { window = window })
  end
  lovr.update(0.016)
  expect.equal(lovr.draw(events.pass), false, 'draw does not submit or veto the pass')
  expect.equal(events.textures, 2, 'each window draws')

  -- The right beam presses the panel in front, which focuses it, and text reaches it.
  hands:button('right', 'trigger', true)
  lovr.update(0.016)
  hands:button('right', 'trigger', false)
  lovr.update(0.016)
  local before = #events.input
  lovr.keypressed('q', 0, false)
  expect.truthy(#events.input > before, 'a key reaches the focused window')
  lovr.keyreleased('q', 0)

  local startupProcesses = generations.programs(events.spawned)
  testing.host.useConfiguration 'lua/lunette-desktop/tests/support/vr-reload'
  local loaded, failure = require('@lunette').reload()
  expect.truthy(loaded, tostring(failure))
  generations.expectReleased(native, startupProcesses, 'the reload')
  lovr.update(0.016)
  expect.equal(lovr.draw(events.pass), false, 'the reloaded configuration draws')

  expect.equal(lovr.quit(), false, 'quit does not veto')
  expect.equal(#testing.host.shutdown(), 0, 'the failures of the shutdown')
  native.assertResourcesReleased()
end)

return test
