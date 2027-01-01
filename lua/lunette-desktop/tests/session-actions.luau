-- Every shipped session action is reachable through the wrist menu.
local testing = require '@testing'
local expect = testing.expect
local adapter = require '@lunette-plugin/adapter'
local desktop = require '@lunette-desktop'
local vrUi = require '@testing/vr-ui'
local uiHost = require '@lunette-contracts/ui-host'
local uiPanels = require '@testing/ui-panels'
local wristMenu = require '@testing/wrist-menu'
local menu = require '@lunette-contracts/menu'
local display = require '@lunette-contracts/keyboard-display'
local workspaces = require '@lunette-contracts/workspaces'
local surfaces = require '@lunette-contracts/surfaces'
local lunette = require '@lunette'
local test = testing.suite()

test('wrist menu actions are VR accessible', function(): ()
  local native = testing.native()
  local services: {
    menu: menu.Service?,
    display: display.Service?,
    workspaces: workspaces.Service?,
    surfaces: surfaces.Service?,
  } =
    {}
  local observer = adapter.define {
    name = 'session-action-observer',
    requires = {
      menu.capability,
      display.capability,
      workspaces.capability,
      surfaces.capability,
    },
    init = function(context: adapter.Context): ()
      services.menu = context:require(menu.capability)
      services.display = context:require(display.capability)
      services.workspaces = context:require(workspaces.capability)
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
  local work = assert(services.workspaces)
  local switcher = 'desktop/workspace-menu'
  local submenu = wristMenu.row(switcher) .. '/submenu'
  local function chooseItem(path: string): ()
    local target = assert(panels:node(wristMenu.LIST, path))
    fixture:click({
      pose = target:pose(),
      width = 1,
      height = 1,
      logicalWidth = 1,
      logicalHeight = 1,
      visible = true,
    }, 0.5, 0.5, 'right')
    fixture:step()
  end
  local function switch(name: string, filter: boolean?): ()
    wristMenu.open(fixture, panels)
    invoke(switcher)
    expect.truthy(panels:node(wristMenu.LIST, submenu .. '/filter'), 'the workspace flyout has a search field')
    for index, item in assert(services.menu):listItems(switcher) do
      if item.label == name then
        local row = index + 1
        if filter then
          panels:click(fixture, wristMenu.LIST, submenu .. '/filter', 'right')
          expect.truthy(services.display:isVisible(), 'the filter opens the shared keyboard')
          native.captureText(name)
          fixture:step()
          fixture:step()
          expect.equal(assert(panels:node(wristMenu.LIST, submenu .. '/filter')).props.value, name)
          row = 1
        end
        chooseItem(`{submenu}/items/row-{row}/{uiHost.keyOf(item.id)}`)
        return
      end
    end
    error('no workspace named ' .. name)
  end
  switch('side', true)
  expect.equal(work:active().name, 'side', 'a pointer chooses the side workspace')
  wristMenu.open(fixture, panels)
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
  local manager = assert(panels:panel 'desktop/manager')
  local main: workspaces.Id? = nil
  for _, workspace in services.workspaces:list() do
    if workspace.name == 'main' then
      main = workspace.id
    end
  end
  switch 'main'
  wristMenu.open(fixture, panels)
  expect.truthy(manager.hidden, 'switching away hides the manager')
  invoke 'desktop/manager/open'
  expect.truthy(not manager.hidden and panels:panel 'desktop/manager' == manager, 'Plugins shows the existing panel')
  expect.truthy(
    services.workspaces:memberships(manager:surface())[assert(main)],
    'the manager moved to the active workspace'
  )
  wristMenu.close(fixture, panels)
  expect.falsy(panels:pressable(wristMenu.LIST), 'Close puts the list away')
  expect.truthy(panels:pressable(wristMenu.PANEL), 'and the gauntlet stays on the wrist')
  wristMenu.open(fixture, panels)
  invoke(switcher)
  chooseItem(`{submenu}/items/row-2/manage`)
  local manage = 'desktop/workspace-menu/manage'
  local function manageClick(path: string): ()
    panels:click(fixture, manage, 'body/' .. path, 'right')
  end
  manageClick 'create'
  local made = work:active().id
  expect.equal(work:active().name, nil, 'create switches to an unnamed workspace')
  expect.truthy(services.display:isVisible(), 'the name field opens the shared keyboard')
  -- The fake keyboard layout emits text for Q, the second key of the second row.
  panels:click(fixture, 'desktop/keyboard', 'body/keys/2-2', 'right')
  expect.equal(assert(panels:node(manage, 'body/editor/name')).props.value, 'q', 'the shared keyboard types the name')
  manageClick 'editor/buttons/save'
  expect.equal(work:active().name, 'q', 'saving names the new workspace')
  manageClick 'actions/buttons/earlier'
  local items = assert(services.menu):listItems(switcher)
  expect.equal(items[3].id, 'workspace/' .. made, 'moving changes the switcher order')
  expect.equal(items[3].trailing, 'Active', 'the active marker follows the workspace ID')
  assert(work:assign(manager:surface(), made))
  manageClick 'actions/delete'
  expect.equal(work:active().id, made, 'the first delete press does not delete a populated workspace')
  local destination = assert(panels:node(manage, 'body/confirmation/destination'))
  expect.truthy(string.find(destination.props.text, 'to main.', 1, true), 'the confirmation names the destination')
  manageClick 'confirmation/buttons/confirm'
  expect.equal(work:active().id, main, 'confirmation activates the announced destination')
  expect.truthy(work:memberships(manager:surface())[assert(main)], 'the panel moves to that destination')
  local shutdown = testing.host.shutdown()
  expect.equal(#shutdown, 0, 'the session releases its resources: ' .. table.concat(shutdown, '\n'))
  native.assertResourcesReleased()
end)

return test
