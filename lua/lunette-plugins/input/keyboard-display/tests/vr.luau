local testing = require '@testing'
local expect = testing.expect
local focus = require '@lunette-contracts/focus'
local display = require '@lunette-contracts/keyboard-display'
local surfaces = require '@lunette-contracts/surfaces'
local uiHost = require '@lunette-contracts/ui-host'
local keyboard = require '@lunette-plugins/input/keyboard'
local vrUi = require '@testing/vr-ui'
local virtualKeyboard = require '@testing/virtual-keyboard'
local uiPanels = require '@testing/ui-panels'
local fields = require './support/fields'
local test = testing.suite()

type Environment = {
  running: vrUi.Fixture,
  panels: uiPanels.Recorder,
  fields: fields.Fields,
  focus: focus.Service,
  display: display.Service,
  surfaces: surfaces.Service,
  host: uiHost.Service,
  hostOwner: focus.Owner,
}

local FIELDS = 'Shared keyboard fields'

local function boot(): Environment
  local panels = uiPanels.new()
  local state = fields.new()
  local running = vrUi.boot {
    'frame',
    'theme',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    {
      id = 'laser',
      definition = require('@lunette-plugins/input/laser').definition,
      config = { aim = { enabled = false }, triggerLock = { enabled = false } },
    },
    {
      id = 'keyboard',
      definition = keyboard.define {
        rows = {
          {
            { label = 'Insert', action = { kind = 'text', text = '!' } },
            { label = 'Hide', action = { kind = 'hide' } },
          },
        },
        layers = {},
      },
    },
    'desktop/pointing',
    panels.entry,
    'ui-standard',
    { id = 'desktop/keyboard', definition = require('../').definition },
    {
      id = 'fields',
      definition = fields.definition(state, { name = FIELDS, pose = lovr.math.newMat4():translate(0, 1.5, -2) }),
    },
  }
  local session = assert(running.session)
  running:step()
  local host = session:observe(uiHost.capability)
  return {
    host = host.service,
    hostOwner = host.context,
    running = running,
    panels = panels,
    fields = state,
    focus = assert(session:observe(focus.capability).service),
    display = assert(session:observe(display.capability).service),
    surfaces = assert(session:observe(surfaces.capability).service),
  }
end

local KEYBOARD = virtualKeyboard.PANEL

local function position(pose: Mat4): vector
  return vector.pack(pose:getPosition())
end

test('controller clicks on fields share one keyboard that types, and its Hide key keeps the draft', function()
  local env = boot()
  local running = env.running
  expect.equal(running:keyboardCount(), 0, 'the display starts without a board')
  env.panels:click(running, FIELDS, 'body/first')
  running:step()
  local panel = assert(env.panels:panel(KEYBOARD), 'field interaction shows the keyboard')
  expect.equal(running:keyboardCount(), 1, 'field interaction creates one keyboard')
  virtualKeyboard.click(running, panel, 'Insert')
  expect.equal(env.fields.values.first, 'draft!', 'the left controller types into the right-selected field')
  env.panels:click(running, FIELDS, 'body/second')
  expect.equal(env.panels:panel(KEYBOARD), panel, 'field switching reuses the board')
  virtualKeyboard.click(running, panel, 'Hide')
  expect.equal(env.focus:focused(), nil, 'the keyboard Hide control ends editing')
  expect.falsy(env.display:isVisible())
  expect.equal(env.fields.values.first, 'draft!', 'hiding preserves the draft')
  env.panels:click(running, FIELDS, 'body/first')
  expect.equal(env.panels:panel(KEYBOARD), panel, 'a fresh click resumes on the same board')
  expect.equal(running:keyboardCount(), 1, 'no second desktop keyboard is created')
  running:close()
end)

test('Close in the keyboard header hides the keyboard and keeps the draft', function()
  local env = boot()
  local running = env.running
  env.panels:click(running, FIELDS, 'body/first')
  running:step()
  expect.truthy(env.panels:pressable(KEYBOARD), 'the keyboard takes input')
  env.panels:click(running, KEYBOARD, 'header/band/close')
  expect.falsy(env.display:isVisible(), 'Close hides the keyboard')
  expect.falsy(env.panels:pressable(KEYBOARD), 'its panel hides with it')
  expect.equal(env.focus:focused(), nil, 'Close ends editing')
  expect.equal(env.fields.values.first, 'draft', 'Close keeps the field text')
  running:close()
end)

test('suppressing the keyboard hides its panel and keeps the intent to show it', function()
  local env = boot()
  local running = env.running
  expect.truthy(env.display:show())
  running:step()
  local owner = assert(running.session):observe(display.capability).context
  local effect = env.display:suppress(owner)
  running:step()
  expect.falsy(env.panels:pressable(KEYBOARD), 'a suppressed keyboard takes no input')
  expect.truthy(env.display:isVisible(), 'and is still wanted')
  effect:dispose()
  running:step()
  expect.truthy(env.panels:pressable(KEYBOARD), 'it returns')
  running:close()
end)

test('a trigger drag on the header carries the keyboard', function()
  local env = boot()
  local running = env.running
  env.panels:click(running, FIELDS, 'body/first')
  running:step()
  local panel = assert(env.panels:panel(KEYBOARD), 'the keyboard is shown')
  local header = assert(env.panels:node(KEYBOARD, 'header/band'), 'the keyboard has a header')
  local start = position(panel:pose())
  -- The drag starts at the left end of the band, clear of its title and controls.
  local origin = lovr.math.newMat4(header:pose()):translate(-header.bounds.width / 2 + 0.005, 0, 0.5)
  running:pose('right', origin)
  running:tracked('right', true)
  running:step()
  running:button('right', 'trigger', true)
  running:step()
  local destination = lovr.math.newMat4(origin):translate(0.3, 0.1, -0.1)
  running:pose('right', destination)
  running:step()
  running:button('right', 'trigger', false)
  running:step()
  -- The keyboard follows the controller's displacement in the world.
  local wanted = start + position(destination) - position(origin)
  local moved = position(panel:pose())
  expect.near(moved.x, wanted.x, 1e-4, 'the keyboard moves in x')
  expect.near(moved.y, wanted.y, 1e-4, 'the keyboard moves in y')
  expect.near(moved.z, wanted.z, 1e-4, 'the keyboard moves in z')
  running:close()
end)

test('typing neither closes a popup nor waits for a session dialog', function()
  local env = boot()
  local running = env.running
  expect.truthy(env.display:show())
  running:step()
  local panel = assert(env.panels:panel(KEYBOARD))
  local function settingsOf(name: string): uiHost.Node?
    return env.host:find(`{name}:header/band/settings/popup`)
  end
  env.panels:click(running, FIELDS, 'header/band/settings/gear')
  expect.truthy(settingsOf(FIELDS), 'the popup opens')
  virtualKeyboard.click(running, panel, 'Insert')
  expect.truthy(settingsOf(FIELDS), 'a key leaves the popup of another panel open')
  env.panels:click(running, KEYBOARD, 'header/band/settings/gear')
  expect.truthy(settingsOf(FIELDS) and settingsOf(KEYBOARD), 'the keyboard opens its own beside it')
  virtualKeyboard.click(running, panel, 'Insert')
  expect.falsy(settingsOf(KEYBOARD), 'a key closes the popup of the keyboard')
  env.panels:click(running, FIELDS, 'body/first')
  expect.falsy(settingsOf(FIELDS), 'a press on an ordinary panel closes its popup')

  local before = env.fields.values.first
  env.host:newPanel(env.hostOwner, {
    name = 'blocking dialog',
    presentation = 'dialog',
    modality = 'session',
    width = 0.2,
    height = 0.1,
  })
  running:step()
  virtualKeyboard.click(running, panel, 'Insert')
  expect.truthy(#env.fields.values.first > #before, 'the keyboard types while a dialog blocks the session')
  running:close()
end)

return test
