local testing = require '@testing'
local menu = require '@lunette-contracts/menu'
local uiHost = require '@lunette-contracts/ui-host'
local workspaces = require '@lunette-contracts/workspaces'
local fixture = require '@lunette-plugins/manipulation/chords/tests/support/fixture'
local provider = require '@lunette-plugins/workspace/service'
local switcher = require '../'

local expect = testing.expect
local test = testing.suite()

local function start(): (fixture.Fixture, workspaces.Service)
  local env = fixture.new {
    entries = {
      'ui-host',
      'ui-standard',
      'menu',
      { id = 'desktop/workspaces', definition = provider.definition, config = { names = { 'Main', 'Web', 'Notes' } } },
      { id = 'desktop/workspace-menu', definition = switcher.definition },
    },
  }
  return env, env.session:observe(workspaces.capability).service
end

local function named(ws: workspaces.Service, name: string): workspaces.Id
  for _, workspace in ws:list() do
    if workspace.name == name then
      return workspace.id
    end
  end
  error('missing workspace ' .. name)
end

test('workspace keys switch by list order, reorder, and stop at an empty unnamed workspace', function(): ()
  local env, ws = start()
  local main, notes = named(ws, 'Main'), named(ws, 'Notes')
  env:chord 'pageup'
  expect.equal(ws:active().id, main, 'previous does not wrap')
  env:chord '3'
  expect.equal(ws:active().id, notes, 'digit switches by position')
  env:press { 'lgui', 'lshift', 'pageup' }
  expect.equal(ws:active().id, notes, 'reorder leaves the active workspace unchanged')
  env:chord '2'
  expect.equal(ws:active().id, notes, 'digit follows the new position')
  env:chord 'pagedown'
  expect.equal(ws:active().name, 'Web', 'next follows the new position')
  env:chord 'pagedown'
  local blank = ws:active()
  expect.equal(blank.name, nil, 'next past the end creates an unnamed workspace')
  env:chord 'pagedown'
  expect.equal(ws:active().id, blank.id, 'next does not create a second empty unnamed workspace')
  expect.equal(#ws:list(), 4, 'only one workspace was created')
  env:close()
end)

test('a number past the end creates a workspace, and sends or takes panels to one', function(): ()
  local env, ws = start()
  local main = ws:active().id
  local mouse = env:mouse()
  local panel, second = env:window(1), env:window(2, lovr.math.newMat4():translate(0.9, 0, -1))
  env:select(panel)
  assert(env.selection:add(env:target(second)))
  env:point(mouse, vector.pack(0, 0, -1))
  env:press { 'lgui', 'lctrl', '7' }
  local sent = assert(next(ws:memberships(panel)))
  expect.equal(#ws:list(), 4, 'one workspace is created')
  expect.truthy(sent ~= main and ws:memberships(second)[sent], 'the selected group goes there together')
  expect.equal(ws:active().id, main, 'without a switch')
  env:chord '4'
  expect.equal(ws:active().id, sent, 'it is the fourth in the list')
  env:chord '9'
  local blank = ws:active()
  expect.truthy(blank.id ~= sent and blank.name == nil, 'a number past the end goes to a new workspace')
  env:chord '9'
  expect.equal(ws:active().id, blank.id, 'which is not replaced by another one while it is new')
  expect.equal(#ws:list(), 5)
  env:close()
end)

test('the name chord opens the field for the active workspace', function(): ()
  local env, ws = start()
  env:chord '2'
  env:chord 'n'
  local ui = env.session:observe(uiHost.capability).service
  local field =
    assert(ui:find 'desktop/workspace-menu/manage:body/editor/name', 'the active workspace name field is open')
  expect.equal(field.props.value, ws:active().name, 'the field starts with the active workspace name')
  env:close()
end)

test('a selected panel keeps its depth nudge and Ctrl sends only the hovered panel or its group', function(): ()
  local env, ws = start()
  local mouse = env:mouse()
  local panel = env:window(1)
  local second = env:window(2, lovr.math.newMat4():translate(0.9, 0, -1))
  local other = env:window(3, lovr.math.newMat4():translate(-0.9, 0, -1))
  local main, web, notes = named(ws, 'Main'), named(ws, 'Web'), named(ws, 'Notes')
  env:select(panel)
  local startDepth = select(3, assert(panel.pose):getPosition())
  env:chord 'pagedown'
  expect.equal(ws:active().id, main, 'a selection shadows the workspace switch')
  expect.truthy(select(3, assert(panel.pose):getPosition()) > startDepth, 'the selected panel moves nearer')
  assert(env.selection:add(env:target(second)))
  env:point(mouse, vector.pack(-0.9, 0, -1))
  env:press { 'lgui', 'lctrl', '2' }
  expect.truthy(ws:memberships(other)[web], 'a hovered panel outside the group moves alone')
  expect.truthy(ws:memberships(panel)[main] and ws:memberships(second)[main], 'the group did not move')
  env:point(mouse, vector.pack(0, 0, -1))
  env:press { 'lgui', 'lctrl', 'pagedown' }
  expect.truthy(ws:memberships(panel)[web] and ws:memberships(second)[web], 'the hovered group moves together')
  expect.equal(ws:active().id, main, 'sending does not switch')
  env:chord '3'
  local last = env:window(4)
  env:point(mouse, vector.pack(0, 0, -1))
  env:press { 'lgui', 'lctrl', 'pagedown' }
  expect.equal(ws:active().id, notes, 'sending to a new workspace does not activate it')
  local destination = assert(next(ws:memberships(last)))
  expect.truthy(destination ~= notes and #ws:members(destination) == 1, 'the panel becomes the first member')
  env:close()
end)

test('workspace wheel ignores the tail of a panel burst and limits switches over empty space', function(): ()
  local env, ws = start()
  local mouse = env:mouse()
  env:window(1)
  local main, web, notes = named(ws, 'Main'), named(ws, 'Web'), named(ws, 'Notes')
  env:point(mouse, vector.pack(0, 0, -1))
  env.native.events.held.lgui = true
  lovr.keypressed('lgui', 0, false)
  lovr.wheelmoved(0, -1)
  env:point(mouse, vector.pack(1, 0, 0))
  lovr.wheelmoved(0, -1)
  expect.equal(ws:active().id, main, 'the burst began on a panel')
  env.session:update(0.16)
  lovr.wheelmoved(0, -1)
  expect.equal(ws:active().id, web, 'a new burst over empty space switches')
  env.session:update(0.1)
  lovr.wheelmoved(0, -1)
  expect.equal(ws:active().id, web, 'another detent does not switch within the cooldown')
  env.session:update(0.06)
  lovr.wheelmoved(0, -1)
  expect.equal(ws:active().id, notes, 'a later detent switches once the cooldown ends')
  env.native.events.held.lgui = nil
  lovr.keyreleased('lgui', 0)
  env:close()
end)

test('panel actions mark membership and pin and send the context panel’s selected group', function(): ()
  local env, ws = start()
  local panel, second = env:window(1), env:window(2)
  local main, notes = named(ws, 'Main'), named(ws, 'Notes')
  local menus = env.session:observe(menu.capability).service
  local function rowsForPanel(): { [string]: menu.PanelDescriptor }
    local rows: { [string]: menu.PanelDescriptor } = {}
    for _, row in menus:listPanel(panel) do
      rows[row.id] = row
    end
    return rows
  end

  env:select(panel)
  assert(env.selection:add(env:target(second)))
  local rows = rowsForPanel()
  expect.equal(rows['workspaces/send/' .. main].trailing, 'Current', 'the membership is marked next to the label')
  expect.equal(rows['workspaces/send/' .. notes].trailing, nil, 'other workspaces are unmarked')
  local pin = rows['workspaces/pin']
  expect.equal(menus:invokePanel(pin.id, panel, pin.token).kind, 'invoked')
  expect.truthy(ws:isPinned(panel) and ws:isPinned(second), 'pinning applies to both selected panels')
  local unpin = rowsForPanel()['workspaces/unpin']
  expect.equal(menus:invokePanel(unpin.id, panel, unpin.token).kind, 'invoked')
  expect.truthy(not ws:isPinned(panel) and not ws:isPinned(second), 'unpinning applies to both selected panels')
  local send = rowsForPanel()['workspaces/send/' .. notes]
  expect.equal(menus:invokePanel(send.id, panel, send.token).kind, 'invoked')
  expect.truthy(
    ws:memberships(panel)[notes] and ws:memberships(second)[notes],
    'sending applies to both selected panels'
  )
  expect.equal(ws:active().id, main, 'sending leaves the active workspace unchanged')
  expect.equal(
    rowsForPanel()[send.id].trailing,
    'Current',
    'the panel membership is marked instead of the active workspace'
  )
  local create = rowsForPanel()['workspaces/send-to-new']
  expect.equal(create.label, 'New workspace')
  expect.equal(menus:invokePanel(create.id, panel, create.token).kind, 'invoked')
  local made = assert(next(ws:memberships(panel)))
  expect.truthy(made ~= notes and ws:memberships(second)[made], 'a new workspace takes both selected panels')
  expect.equal(#ws:members(made), 2)
  expect.equal(ws:active().id, main, 'without a switch')
  env:close()
end)

return test
