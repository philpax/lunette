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

  env.native.changeCapture { change = 'pending', state = 'pending', source = 'evdev' }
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
  env.native.changeCapture { change = 'ended', state = 'inactive', source = 'evdev', reason = 'request' }
  env.running:step()
  expect.falsy(shortcut(env).props.active, 'the gauntlet shows capture ended')
  env.running:close()
end)

test('under the portal, the list row explains that the screen edge starts capture', function()
  local env = environment.boot {
    wrist = true,
    setup = function(native: testing.Native)
      native.events.capture.status.source = 'portal'
      native.events.capture.status.activation = 'barrier'
    end,
  }
  local explanation = 'Capture starts when the host pointer crosses the right edge of the rightmost screen.'
  expect.truthy(shortcut(env).props.disabled, 'the gauntlet button cannot start portal capture')
  expect.equal(shortcut(env).props.disabledReason, explanation)
  wristMenu.open(env.running, env.panels, 'right')
  local row = assert(env.panels:node(wristMenu.LIST, wristMenu.row(presentation.ACTION_ID)))
  expect.equal(row.props.disabledReason, explanation, 'the list row explains how capture starts')
  expect.equal(row.props.onActivate, nil, 'the row cannot start portal capture')
  env.native.changeCapture { change = 'started', state = 'active', source = 'portal' }
  env.running:step()
  row = assert(env.panels:node(wristMenu.LIST, wristMenu.row(presentation.ACTION_ID)))
  expect.truthy(row.props.selected, 'the row shows active portal capture')
  env.panels:click(env.running, wristMenu.LIST, wristMenu.row(presentation.ACTION_ID), 'right')
  expect.equal(table.concat(env.native.events.capture.requests, ' '), 'stop', 'and ends it')
  env.running:close()
end)

return test
