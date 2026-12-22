local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local wristMenu = require '@testing/wrist-menu'
local presentation = require '../private/presentation'
local environment = require './support/environment'
local expect = testing.expect
local test = testing.suite()

local SHORTCUT = 'shortcuts/' .. uiHost.keyOf(presentation.ACTION_ID)

local function shortcut(env: environment.Environment): uiHost.Node
  return assert(env.panels:node(wristMenu.PANEL, SHORTCUT), 'the gauntlet shows the capture toggle by default')
end

test('the gauntlet shows the capture state, and its button ends capture', function()
  local env = environment.boot { wrist = true }
  local button = shortcut(env)
  expect.falsy(button.props.active, 'capture starts inactive')
  expect.equal(button.props.icon.data, presentation.ICONS.inactive)

  env.native.changeCapture { change = 'pending', state = 'pending', reason = 'held' }
  env.running:step()
  button = shortcut(env)
  expect.equal(button.props.icon.data, presentation.ICONS.pending, 'a waiting start has its own icon')

  env.native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  env.running:step()
  button = shortcut(env)
  expect.truthy(button.props.active, 'active capture draws in the accent')
  expect.equal(button.props.icon.data, presentation.ICONS.active)

  env.panels:click(env.running, wristMenu.PANEL, SHORTCUT, 'right')
  expect.equal(table.concat(env.native.events.capture.requests, ' '), 'stop', 'the button ends capture')
  env.native.changeCapture { change = 'ended', state = 'inactive', reason = 'request' }
  env.running:step()
  expect.falsy(shortcut(env).props.active, 'the gauntlet shows capture ended')
  env.running:close()
end)

return test
