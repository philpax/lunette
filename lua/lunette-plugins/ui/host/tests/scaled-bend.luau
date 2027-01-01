-- Covers the bend of a toolkit panel that scales. The panel scales as a whole, so its own curve, which the properties
-- store saves, never changes; its surface reports the curve in the metres of its width, as the frame, the gizmo, and
-- snapping read it; and a bend proposed for the surface reaches the panel at whatever scale it has.
local testing = require '@testing'
local fixture = require '@testing/ui-host'
local interaction = require '@lunette-contracts/interaction'
local history = require '@lunette-contracts/history'
local vocabulary = require '@lunette-contracts/vocabulary'
local curved = require '@lunette-plugins/graphics/curved-surface'
local expect = testing.expect
local test = testing.suite()

type Bent = {
  state: fixture.State,
  surface: vocabulary.Surface,
  service: interaction.Service,
  owner: testing.Context,
  history: history.Service,
  -- How many times the panel announced a committed property.
  changes: number,
}

local function boot(curve: number): Bent
  local state = fixture.boot {
    width = 0.7,
    height = 0.3,
    plugins = { { definition = require('@lunette-plugins/session/history').definition(), config = {} } },
  }
  state.panel:setCurve(curve)
  local session = assert(state.fixture.session)
  local observed = session:observe(interaction.capability)
  local env: Bent = {
    state = state,
    surface = assert(state.panel:surface()),
    service = assert(observed.service),
    owner = assert(observed.context),
    history = assert(session:observe(history.capability).service),
    changes = 0,
  }
  state.service:onPropertiesChanged(state.owner, {
    run = function(): ()
      env.changes += 1
    end,
  })
  return env
end

local function begin(env: Bent): interaction.SessionControl
  return assert(env.service:begin(env.owner, { target = assert(env.service:targetFor(env.surface)) }))
end

local function turn(surface: vocabulary.Surface): number
  return assert(surface.curve) * assert(surface.width)
end

test('a scale keeps the exact curve of the panel and the angle that its surface turns through', function()
  local env = boot(1.3)
  local angle = turn(env.surface)
  local cancelled = begin(env)
  for _, width in { 0.9, 2.3, 0.31, 1.7 } do
    cancelled:propose { scale = width }
    expect.near(assert(env.surface.width), width, 1e-12, 'the scale applies')
    expect.near(turn(env.surface), angle, 1e-12, `the angle at {width} m`)
    expect.equal(env.state.panel:curve(), 1.3, 'the curve of the panel')
  end
  cancelled:cancel 'user'
  expect.equal(env.state.panel:curve(), 1.3, 'which a cancellation leaves')
  expect.equal(env.changes, 0, 'and nothing is kept')

  local committed = begin(env)
  committed:propose { scale = 2.3 }
  committed:commit()
  expect.equal(env.history:view().entries[1].label, 'scale panel', 'the history names a scale')
  expect.equal(env.history:undo().kind, 'applied', 'undo applies')
  expect.equal(env.history:redo().kind, 'applied', 'redo applies')
  expect.equal(env.history:undo().kind, 'applied', 'and undo again')
  expect.equal(env.state.panel:curve(), 1.3, 'and none of them changes the curve')
  env.state.fixture:close()
end)

test('an undone bend and scale each leave the panel ready for the one before', function()
  local env = boot(0)
  local bend = begin(env)
  bend:propose { curvature = { curve = 0.9, axis = 0 } }
  bend:commit()
  local scale = begin(env)
  scale:propose { scale = 1.9 }
  scale:commit()
  expect.equal(env.history:undo().kind, 'applied', 'the scale')
  expect.equal(env.history:undo().kind, 'applied', 'and then the bend')
  expect.equal(env.state.panel:curve(), 0, 'which leaves the panel flat')
  env.state.fixture:close()
end)

test('the surface of a scaled panel has the shape that the panel is drawn and hit with', function()
  local env = boot(2)
  local setSize = assert(env.surface.setSize)
  setSize(env.surface, 1.4)
  env.state.fixture:step()
  local shape = curved.surface(
    assert(env.surface.width),
    assert(env.surface.height),
    assert(env.surface.curve),
    env.surface.curveAxis or 0
  )
  local pose = assert(env.surface.pose)
  for _, along in { 0.1, 0.5, 0.8 } do
    local at = lovr.math.mat4(pose):mul(curved.frame(shape, 1.4 * along, assert(env.surface.height) / 2, 0))
    local x, y, z = at:mul(0, 0, 0.2)
    local dx, dy, dz = at:mul(0, 0, -1, 0)
    local u, _, distance = env.surface:raycast(vector.create(x, y, z), vector.create(dx, dy, dz))
    expect.near(assert(u), 0.7 * along, 1e-4, 'the layout point under the ray')
    expect.near(assert(distance), 0.2, 1e-4, 'on the surface')
  end
  env.state.fixture:close()
end)

test('a bend of a scaled panel is in the metres of its surface', function()
  local env = boot(0)
  local setSize = assert(env.surface.setSize)
  setSize(env.surface, 1.4)
  local control = begin(env)
  control:propose { curvature = { curve = 0.5, axis = 0 } }
  control:commit()
  expect.near(assert(env.surface.curve), 0.5, 1e-12, 'the surface has the curve')
  expect.near(env.state.panel:curve(), 1, 1e-12, 'which is twice as tight in a layout of half the width')
  expect.equal(env.changes, 1, 'and the commit is announced once')
  env.state.fixture:close()
end)

test('a resize and a change of density keep the radius', function()
  local env = boot(1.3)
  local control = begin(env)
  control:propose { contentSize = { width = 1.1, height = 0.3 } }
  expect.near(assert(env.surface.curve), 1.3, 1e-12, 'a wider panel turns farther round')
  control:cancel 'user'
  expect.equal(env.state.panel:curve(), 1.3, 'the cancellation leaves the curve')
  local dense = begin(env)
  dense:propose { contentSize = { width = 1.4, height = 0.6 }, scale = 0.7 }
  expect.near(assert(env.surface.width), 0.7, 1e-12, 'a denser panel keeps its size in metres')
  expect.near(assert(env.surface.curve), 1.3, 1e-12, 'and its bend')
  dense:cancel 'user'
  expect.near(env.state.panel:curve(), 1.3, 1e-12, 'the cancellation restores the curve')
  env.state.fixture:close()
end)

return test
