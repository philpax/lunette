-- Covers a window titlebar's context menu: its menu control lists the window's actions, Face, Adjust, Undo, and Redo,
-- and runs them on the window; the mouse's secondary button on the titlebar opens it, unless a modifier or AltGr makes
-- the press another binding's; and without a menu provider the secondary button opens nothing and passes on.
local testing = require '@testing'
local plugin = require '@lunette-plugin'
local expect = testing.expect
local uiHost = require '@lunette-contracts/ui-host'
local panels = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local selection = require '@lunette-contracts/selection'
local history = require '@lunette-contracts/history'
local surfaces = require '@lunette-contracts/surfaces'
local vrUi = require '@testing/vr-ui'
local fixture = require '@testing/ui-host'
local test = testing.suite()

local WINDOW = 'desktop/decorations/window/7'
local MENU = `{WINDOW}:header/band/menu`

type Environment = {
  running: vrUi.Fixture,
  host: uiHost.Service,
  panel: panels.Panel,
  interaction: testing.Observed<interaction.Service>,
}

-- Boots the desktop's titlebars, with the menu provider unless `withoutMenu` holds.
local function boot(withoutMenu: boolean?): Environment
  local native = testing.native()
  local entries: { testing.Entry } = {
    'frame',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    'desktop/grab',
    'theme',
    'laser',
    'keyboard',
    'desktop/pointing',
    'panels',
    'ui-host',
    'ui-standard',
    'menu',
    'history',
    'selection',
    'desktop/render',
    'desktop/decorations',
  }
  if withoutMenu then
    table.remove(entries, assert(table.find(entries, 'menu')))
  end
  local running = vrUi.boot(entries, { native = native })
  local session = assert(running.session)
  local registry = session:observe(panels.capability)
  local panel = assert(registry.service):fromWindow(assert(registry.context), native.newWindow(7), {
    pose = lovr.math.newMat4():translate(-1, 1, -2):rotate(0.6, 0, 1, 0),
    width = 1,
  })
  running:step()
  running:step()
  return {
    running = running,
    host = assert(session:observe(uiHost.capability).service),
    panel = panel,
    interaction = session:observe(interaction.capability),
  }
end

local function row(id: string): string
  return `{MENU}/popup/{uiHost.keyOf(id)}`
end

local function find(env: Environment, path: string): uiHost.Node?
  return env.host:find(path)
end

local function click(env: Environment, path: string): ()
  env.running:click(fixture.nodeGeometry(assert(find(env, path), `no node at {path}`)), 0.5, 0.5)
  env.running:step()
end

-- Presses and releases a mouse button along the node's inward normal.
local function mouseClick(env: Environment, pointer: interaction.Pointer, path: string, button: 'left' | 'right'): ()
  local node = assert(find(env, path), `no node at {path}`)
  local pose = node:pose()
  local x, y, z = pose:getPosition()
  local ox, oy, oz = pose:mul(0, 0, 0.5)
  local origin = vector.create(ox, oy, oz)
  local direction = vector.normalize(vector.create(x, y, z) - origin)
  local offered = assert(env.running.session):observe(surfaces.capability)
  for _, pressed in { false, true, false } do
    pointer:update({
      origin = origin,
      direction = direction,
      pose = lovr.math.newMat4():translate(ox, oy, oz),
      buttons = { [button] = pressed },
      grip = false,
      dt = 0.016,
    }, assert(offered.service):all())
  end
  env.running:step()
end

test("a titlebar's menu control lists the window's actions and runs them on the window", function()
  local env = boot()
  local session = assert(env.running.session)
  local chosen = assert(session:observe(selection.capability).service)
  local entries = assert(session:observe(history.capability).service)
  local target = assert(assert(env.interaction.service):targetFor(env.panel :: any))
  click(env, `{MENU}/control/face`)
  for _, id in { 'desktop/grab/face', 'selection/adjust', 'history/undo', 'history/redo' } do
    expect.truthy(find(env, row(id)), `the menu lists {id}`)
  end
  click(env, row 'selection/adjust')
  expect.truthy(chosen:selected(target), 'Adjust selects the window')
  expect.equal(find(env, `{MENU}/popup`), nil, 'and closes the menu')
  local before = lovr.math.newMat4(env.panel.pose)
  click(env, `{MENU}/control/face`)
  click(env, row 'desktop/grab/face')
  expect.falsy(before:equals(env.panel.pose), 'Face turns the window')
  expect.equal(#entries:view().entries, 1, 'as one change in the history')
  click(env, `{MENU}/control/face`)
  local undo = assert(find(env, row 'history/undo' .. '/label'))
  expect.equal(undo.props.text, 'Undo ' .. entries:view().entries[1].label, 'Undo names the change it would apply')
  click(env, row 'history/undo')
  expect.truthy(before:equals(env.panel.pose), 'and Undo turns the window back')
  env.running:close()
end)

test('the secondary mouse button on a titlebar opens its context menu, and not with a modifier held', function()
  local env = boot()
  local mouse = assert(env.interaction.service):newPointer(assert(env.interaction.context), { kind = 'mouse' })
  mouseClick(env, mouse, `{WINDOW}:header/band/title`, 'right')
  expect.truthy(find(env, `{MENU}/popup`), 'the secondary button opens the menu')
  expect.truthy(find(env, row 'selection/adjust'), "with the window's actions")
  local control = assert(find(env, `{MENU}/control`))
  expect.truthy(control.props.active, 'and the menu control shows it open')
  click(env, `{MENU}/control/face`)
  expect.equal(find(env, `{MENU}/popup`), nil, 'the menu control closes it again')
  for _, key in { 'lgui', 'ralt' } :: { KeyCode } do
    env.running.native.events.held[key] = true
    mouseClick(env, mouse, `{WINDOW}:header/band/title`, 'right')
    env.running.native.events.held[key] = nil
    env.running:step()
    expect.equal(find(env, `{MENU}/popup`), nil, `{key} makes the press another binding, so the menu stays shut`)
  end
  env.running:close()
end)

test('without a menu provider the secondary button on a titlebar opens nothing and passes on', function()
  local env = boot(true)
  local seen = 0
  assert(env.running.session):use(plugin.consumer<<{}, {}>>({
    name = 'testing/secondary-edges',
    requires = { interaction.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      local service: interaction.Service = context:require(interaction.capability)
      service:onEdge(context, {
        run = function(_pointer: interaction.Pointer, _input: interaction.Input, edge: interaction.Edge): ()
          if edge.secondary then
            seen += 1
          end
        end,
      })
    end,
  }).definition)
  local mouse = assert(env.interaction.service):newPointer(assert(env.interaction.context), { kind = 'mouse' })
  mouseClick(env, mouse, `{WINDOW}:header/band/title`, 'right')
  expect.equal(seen, 1, 'the press is not consumed')
  local control = find(env, `{MENU}/control`)
  expect.truthy(control == nil or not control.props.active, 'and no menu opens')
  env.running:close()
end)

test('a mouse click on the selection toggle adds and removes its window', function()
  local env = boot()
  local service = assert(env.running.session:observe(selection.capability).service)
  local target = assert(service:forSurface(env.panel))
  local mouse = assert(env.interaction.service):newPointer(assert(env.interaction.context), { kind = 'mouse' })
  local path = `{WINDOW}:header/band/selection/face`
  mouseClick(env, mouse, path, 'left')
  expect.truthy(service:selected(target), 'the mouse selects the window')
  mouseClick(env, mouse, path, 'left')
  expect.falsy(service:selected(target), 'the mouse removes it again')
  env.running:close()
end)

return test
