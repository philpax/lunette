-- Every shipped session action is reachable through the wrist menu.
local testing = require '@testing'
local expect = testing.expect
local plugin = require '@lunette-plugin'
local adapter = require '@lunette-plugin/adapter'
local desktop = require '@lunette-desktop'
local vrUi = require '@testing/vr-ui'
local uiPanels = require '@testing/ui-panels'
local wristMenu = require '@testing/wrist-menu'
local menu = require '@lunette-contracts/menu'
local display = require '@lunette-contracts/keyboard-display'
local tags = require '@lunette-contracts/tags'
local surfaces = require '@lunette-contracts/surfaces'
local lunette = require '@lunette'
local test = testing.suite()

test('wrist menu actions are VR accessible', function(): ()
  local native = testing.native()
  local services: {
    menu: menu.Service?,
    display: display.Service?,
    tags: tags.Service?,
    surfaces: surfaces.Service?,
  } =
    {}
  local observer = adapter.define {
    name = 'session-action-observer',
    requires = {
      menu.capability,
      display.capability,
      tags.capability,
      surfaces.capability,
    },
    init = function(context: adapter.Context): ()
      services.menu = context:require(menu.capability)
      services.display = context:require(display.capability)
      services.tags = context:require(tags.capability)
      services.surfaces = context:require(surfaces.capability)
    end,
  }
  local panels = uiPanels.new()
  desktop.run {
    settings = { ['desktop/workspaces'] = { names = { 'main', 'side' } } },
    patches = {
      {
        id = 'laser',
        config = { filter = { enabled = false }, gain = { enabled = false }, triggerLock = { enabled = false } },
      },
      { id = 'ui-host', definition = panels.definition },
      { insert = { id = 'session-action-observer', definition = observer } },
    },
  }
  lovr.load()
  local reloads = 0
  lunette.reload = function(): boolean
    reloads += 1
    return true
  end
  local recenters = 0
  lovr.headset.getRecenterStatus = function(): string
    return 'available'
  end
  lovr.headset.recenter = function(): boolean
    recenters += 1
    return true
  end
  local fixture = vrUi.attach(native)
  fixture:pose('left', lovr.math.newMat4():translate(0, 1.2, -0.5))
  fixture:tracked('left', true)
  fixture:step()
  wristMenu.open(fixture, panels)
  local function invoke(id: string): ()
    panels:click(fixture, wristMenu.LIST, wristMenu.row(id), 'right')
  end
  invoke 'desktop/keyboard/toggle'
  expect.truthy(services.display:isVisible(), 'Keyboard shows the shared board')
  invoke 'desktop/keyboard/toggle'
  expect.falsy(services.display:isVisible(), 'Keyboard hides the shared board')
  invoke 'desktop/workspace/side'
  expect.truthy(services.tags:find('side').selected, 'a pointer chooses the side workspace')
  invoke 'workspace-frame/recenter'
  fixture:step()
  expect.equal(recenters, 1, 'a pointer queues the recenter, with the runtime recenter, for the next input phase')
  invoke 'workspace-frame/lying-down'
  local lyingDown = false
  for _, action in assert(services.menu):list() do
    if action.id == 'workspace-frame/lying-down' then
      lyingDown = action.selected
    end
  end
  expect.truthy(lyingDown, 'a pointer turns the lying-down setting on, and the toggle shows it')
  invoke 'desktop/reload'
  expect.equal(reloads, 1, 'a pointer invokes public reload once')
  -- Panels are the posed surfaces; the frame handles around a panel are surfaces of their own.
  local function posed(): number
    local count = 0
    for _, surface in services.surfaces:all() do
      if surface.setPose then
        count += 1
      end
    end
    return count
  end
  local beforeManager = posed()
  invoke 'desktop/manager/open'
  expect.equal(posed(), beforeManager + 1, 'Plugins opens the manager panel surface')
  wristMenu.close(fixture, panels)
  expect.falsy(panels:pressable(wristMenu.LIST), 'Close puts the list away')
  expect.truthy(panels:pressable(wristMenu.PANEL), 'and the gauntlet stays on the wrist')
  local shutdown = testing.host.shutdown()
  expect.equal(#shutdown, 0, 'the session releases its resources: ' .. table.concat(shutdown, '\n'))
  native.assertResourcesReleased()
end)

return test
