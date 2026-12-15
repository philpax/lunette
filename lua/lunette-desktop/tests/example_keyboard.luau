local testing = require '@testing'
local expect = testing.expect
local desktop = require '@lunette-desktop'
local displayContract = require '@lunette-contracts/keyboard-display'
local uiPanels = require '@testing/ui-panels'
local virtualKeyboard = require '@testing/virtual-keyboard'
local vrUi = require '@testing/vr-ui'

local test = testing.suite()

test('the keyboard example runs, and its split keyboard is shown with its halves apart', function()
  local native = testing.native()
  testing.host.useConfiguration 'examples/keyboard'
  require 'main'
  lovr.load()
  lovr.update(0.016)
  expect.equal(lovr.draw(native.events.pass), false, 'draw does not veto')
  expect.equal(lovr.quit(), false, 'quit does not veto')

  local recorder = uiPanels.new()
  local split = require 'split' :: any
  local fixture = vrUi.boot(
    desktop.compose {
      patches = {
        { id = 'ui-host', definition = recorder.definition },
        { id = 'keyboard', definition = split.definition },
        { insert = { id = 'split-keyboard-style', definition = split.style }, after = 'keyboard' },
      },
    },
    { native = native }
  )
  local display = assert(fixture.session):observe(displayContract.capability).service
  expect.truthy(display:show(), 'the public display opens the keyboard')
  fixture:step()
  local panel = assert(recorder:panel(virtualKeyboard.PANEL), 'the split keyboard is shown')
  local five, six = virtualKeyboard.key(panel, 'digit5'), virtualKeyboard.key(panel, 'digit6')
  expect.near(six.props.x, five.props.x + five.props.width + 1.5 * 0.03, 1e-9, 'the halves are split')
  expect.equal(lovr.draw(native.events.pass), false, 'the styled keys draw')
  fixture:close()
end)

test('the tiny keyboard replaces the provider and types', function()
  local native = testing.native()
  testing.host.useConfiguration 'examples/keyboard'
  local focusContract = require '@lunette-contracts/focus'
  local recorder = uiPanels.new()
  local fixture = vrUi.boot(
    desktop.compose {
      patches = {
        { id = 'ui-host', definition = recorder.definition },
        { id = 'keyboard', definition = (require 'tiny' :: any).definition },
      },
    },
    { native = native }
  )
  local session = assert(fixture.session)
  local focus = session:observe(focusContract.capability)
  local typed: { number } = {}
  focus.service
    :register(focus.context, {
      kind = 'local',
      wantsKeyboard = true,
      receiver = {
        key = function(event: focusContract.KeyEvent): boolean
          typed[#typed + 1] = event.code
          return true
        end,
        text = function(): boolean
          return false
        end,
      },
    })
    :focus()
  fixture:step()
  recorder:click(fixture, virtualKeyboard.PANEL, 'body/keys/y')
  expect.equal(typed[1], 21, 'the y button types')
  recorder:click(fixture, virtualKeyboard.PANEL, 'header/band/close')
  expect.falsy(session:observe(displayContract.capability).service:isVisible(), 'Close hides it')
  fixture:close()
end)

return test
