-- Covers the menu panel: where it opens, the menu binding that opens, focuses, and closes it, and what its rows do.
local testing = require '@testing'
local uiHost = require '@lunette-contracts/ui-host'
local bindings = require '@lunette-contracts/bindings'
local menu = require '@lunette-contracts/menu'
local native = require '@testing/native'
local vrUi = require '@testing/vr-ui'
local uiPanels = require '@testing/ui-panels'
local expect = testing.expect
local test = testing.suite()

local PANEL = 'desktop/menu-panel'
local EYES = vector.create(0, 1.6, 0)

type Fixture = { running: vrUi.Fixture, panels: uiPanels.Recorder }

local function boot(config: { [string]: any }, fake: any?, placed: { [string]: any }?): Fixture
  local panels = uiPanels.new()
  local running = vrUi.boot({
    'frame',
    'surfaces',
    'drops',
    'focus',
    'bindings',
    'interaction',
    'theme',
    'laser',
    'desktop/pointing',
    panels.entry,
    'ui-standard',
    'menu',
    {
      id = 'desktop/placement-memory',
      definition = require('@lunette-plugins/layout/placement-memory').definition,
      config = { placed = placed or {} },
    },
    { id = PANEL, definition = require('../').definition, config = config },
  }, { native = fake })
  return { running = running, panels = panels }
end

local function face(f: Fixture, yaw: number): ()
  f.running.native.events.headPose = lovr.math.newMat4():translate(EYES):rotate(yaw, 0, 1, 0)
end

local function chord(f: Fixture): ()
  local held = f.running.native.events.held
  held.lgui = true
  lovr.keypressed('lgui', 0, false)
  held.m = true
  lovr.keypressed('m', 0, false)
  held.lgui, held.m = nil, nil
  lovr.keyreleased('m', 0)
  lovr.keyreleased('lgui', 0)
  for _ = 1, 4 do
    f.running:step()
  end
end

local function shown(f: Fixture): uiHost.Panel?
  local panel = f.panels:panel(PANEL)
  return if panel and not panel.dead then panel else nil
end

local function position(f: Fixture): vector
  return vector.create(assert(shown(f), 'the panel is open'):pose():getPosition())
end

local function register(f: Fixture, id: string, label: string, run: () -> ()): menu.Registration
  local owner, service = f.running.session:observe(menu.capability).context, nil
  service = assert(f.running.session:observe(menu.capability).service)
  return service:register(owner :: any, { id = id, label = label, group = 'A test', run = run })
end

test('the panel is open at the first start, low and to the right, in the plane of a panel straight ahead', function()
  local f = boot {}
  face(f, 0)
  for _ = 1, 3 do
    f.running:step()
  end
  local at = position(f)
  expect.near(at.x, 0.63, 1e-4, 'to the right')
  expect.near(at.y, 0.9, 1e-4, 'below eye level')
  expect.near(at.z, -0.6, 1e-4, 'ahead')
  local nx = assert(shown(f)):pose():mul(0, 0, 1, 0)
  expect.near(nx, 0, 1e-6, 'its front faces the way that a panel straight ahead does')
  f.running:close()
end)

test('the menu binding opens the panel where it stands, closes it while it has the keys, and opens it again', function()
  local f = boot { visible = false }
  face(f, 0)
  f.running:step()
  expect.equal(shown(f), nil, 'closed, as configured')
  chord(f)
  expect.near(position(f).x, 0.63, 1e-4, 'it opens at its place')
  chord(f)
  expect.equal(shown(f), nil, 'the chord closes the panel that has the keys')
  chord(f)
  expect.truthy(shown(f), 'and opens it again')
  f.running:close()
end)

test('the menu binding brings a panel that is out of view in front of the user', function()
  local f = boot {}
  face(f, 0)
  for _ = 1, 3 do
    f.running:step()
  end
  face(f, math.pi / 2)
  f.running:step()
  expect.near(position(f).x, 0.63, 1e-4, 'it stays where it is until then')
  chord(f)
  local at = position(f)
  expect.near(at.x, -0.6, 1e-4, 'ahead of the head, which faces -X')
  expect.near(at.y, 1.5, 1e-4, 'a little below eye level')
  expect.near(at.z, 0, 1e-4, 'on the line of sight')
  local nx, _, nz = assert(shown(f)):pose():mul(0, 0, 1, 0)
  expect.near(nx, 1, 1e-4, 'facing the head')
  expect.near(nz, 0, 1e-4, 'facing the head squarely')
  f.running:close()
end)

test('a panel that a grab left somewhere opens there, or in front of the user when that is out of view', function()
  for _, case in { { z = -0.8, seen = true }, { z = 0.8, seen = false } } do
    local place = { position = vector.create(0.2, 1.3, case.z), rotation = { 0, 0, 1, 0 } }
    local f = boot({ visible = false }, nil, { [PANEL] = place })
    face(f, 0)
    f.running:step()
    chord(f)
    local wanted = if case.seen then vector.create(0.2, 1.3, -0.8) else vector.create(0, 1.5, -0.6)
    expect.near(vector.magnitude(position(f) - wanted), 0, 1e-4, `a place at z {case.z}`)
    f.running:close()
  end
end)

test('the rows are the actions that plugins register, and a press runs one', function()
  local f = boot {}
  face(f, 0)
  local ran = 0
  local registration = register(f, 'testing/late', 'Late', function(): ()
    ran += 1
  end)
  for _ = 1, 3 do
    f.running:step()
  end
  local path = 'actions/' .. uiHost.keyOf 'testing/late'
  f.panels:click(f.running, PANEL, path)
  expect.equal(ran, 1, 'the press runs the action')
  registration:dispose()
  f.running:step()
  f.running:step()
  expect.equal(f.panels:node(PANEL, path), nil, 'an action that goes takes its row with it')
  f.panels:click(f.running, PANEL, 'header/band/close')
  expect.equal(shown(f), nil, 'the close button closes the panel')
  f.running:close()
end)

test('the panel starts and registers its binding without the headset module', function()
  local fake = native.new()
  -- The headless run that generates the bindings reference has no headset module.
  lovr.headset = nil
  local f = boot({}, fake)
  f.running:step()
  local listed = assert(f.running.session:observe(bindings.capability).service):list()
  local registered = false
  for _, binding in listed.bindings do
    registered = registered or (binding.id == PANEL .. '.summon' and binding.refused == nil)
  end
  expect.truthy(registered, 'the menu binding is registered')
  f.running:close()
end)

return test
