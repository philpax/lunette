-- Covers the menu binding, which opens the action list in front of the user from the keyboard.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local vrUi = require '@testing/vr-ui'
local uiPanels = require '@testing/ui-panels'
local wristMenu = require '@testing/wrist-menu'
local expect = testing.expect
local test = testing.suite()

local function boot(): (vrUi.Fixture, uiPanels.Recorder)
  local panels = uiPanels.new()
  local running = vrUi.boot {
    'frame',
    'surfaces',
    'drops',
    'focus',
    'bindings',
    'interaction',
    'theme',
    'laser',
    panels.entry,
    'ui-standard',
    'menu',
    { id = 'desktop/menu', definition = require('../').definition, config = {} },
  }
  running:step()
  return running, panels
end

local function shown(running: vrUi.Fixture, name: string): boolean
  local host = assert(running.session:observe(uiHost.capability).service)
  for _, registration in host:inspect().registrations do
    if registration.name == name and registration.live then
      return registration.details.visible == true
    end
  end
  return false
end

local function chord(running: vrUi.Fixture): ()
  local held = running.native.events.held
  held.lgui = true
  lovr.keypressed('lgui', 0, false)
  held.space = true
  lovr.keypressed('space', 0, false)
  held.lgui, held.space = nil, nil
end

test('the menu binding opens the list in front of the head, away from the wrist', function()
  local running, panels = boot()
  running.native.events.headPose = lovr.math.newMat4():translate(0, 1.6, 0):rotate(math.pi / 2, 0, 1, 0)
  chord(running)
  running:step()
  expect.truthy(shown(running, wristMenu.LIST), 'the list shows without a tracked wrist')
  local list = assert(panels:panel(wristMenu.LIST))
  local x, y, z = list:pose():getPosition()
  expect.near(x, -0.6, 1e-4, 'ahead of the head, which faces -X')
  expect.near(y, 1.5, 1e-4, 'a little below eye level')
  expect.near(z, 0, 1e-4, 'on the line of sight')
  local nx, _, nz = list:pose():mul(0, 0, 1, 0)
  expect.near(nx, 1, 1e-4, 'facing the head')
  expect.near(nz, 0, 1e-4, 'facing the head squarely')
  running:close()
end)

return test
