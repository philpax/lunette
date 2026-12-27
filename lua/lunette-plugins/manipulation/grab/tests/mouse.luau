-- Covers the mouse's coarse gestures: a titlebar drag and a lunette-modifier drag anywhere grab and hold key routing,
-- the wheel is the depth axis inside the grab whatever modifiers are held, a lunette-modifier secondary drag rotates,
-- the lunette modifier with the wheel changes the depth or the scale of the panel under the cursor through one
-- coalescing session, and a modifier that host input capture holds counts as held.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local bindings = require '@lunette-contracts/bindings'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local TUNING = { scrollDeadZone = 0, reachScale = 0.1 }

local function depth(surface: fixture.Surface): number
  return -select(3, surface.pose:getPosition())
end

test('a titlebar drag grabs and holds key routing, and the wheel inside it is the depth axis', function()
  local f = fixture()
  local cursor = f:pointer('mouse', TUNING)
  local panel = f:surface 'panel'
  function panel:triggerGrabs(): boolean
    return true
  end
  f:update(cursor, { panel }, { buttons = { left = true } })
  local session = assert(cursor.session, 'the drag grabs')
  expect.truthy(session.keyRouting, 'a mouse session holds key routing')
  f:keys { 'lgui' }
  f:update(cursor, { panel }, { buttons = { left = true }, scrollY = 1, dt = 1 })
  expect.near(depth(panel), 2 * math.exp(0.1), 1e-4, 'a notch moves the panel by the push scale of its depth')
  f:update(cursor, { panel }, {})
  expect.equal(#f.drops, 1, 'the release commits')
  f:close()
end)

test(
  'the lunette modifier with the primary button grabs anywhere on a panel, and without it the press goes through',
  function()
    local f = fixture()
    local cursor = f:pointer('mouse', TUNING)
    local panel = f:surface 'panel'
    f:update(cursor, { panel }, { buttons = { left = true } })
    expect.equal(cursor.session, nil, 'a plain press on content does not grab')
    expect.equal(#f:matching('press', cursor, panel), 1, 'and reaches the content')
    f:update(cursor, { panel }, {})
    f:keys { 'lshift', 'lgui' }
    f:update(cursor, { panel }, { buttons = { left = true } })
    expect.equal(cursor.session, nil, 'another modifier with it is another gesture')
    f:update(cursor, { panel }, {})
    f:keys { 'lgui' }
    f:update(cursor, { panel }, { buttons = { left = true } })
    expect.truthy(cursor.session, 'the lunette modifier drag grabs')
    f:update(cursor, { panel }, { buttons = { left = true }, x = 0.3 })
    expect.near((panel.pose:getPosition()), 0.3, 1e-4, 'and carries the panel')
    f:update(cursor, { panel }, {})
    f:close()
  end
)

test('the lunette modifier with the secondary button rotates the panel, and its release commits', function()
  local f = fixture()
  local cursor = f:pointer('mouse', TUNING)
  local panel = f:surface 'panel'
  f:keys { 'rgui' }
  f:update(cursor, { panel }, { buttons = { right = true } })
  expect.truthy(cursor.session, 'the secondary drag starts a session')
  f:update(cursor, { panel }, { buttons = { right = true } })
  -- The cursor turns right by a tenth of a radian, so the panel's front turns right by twice that.
  f:update(cursor, { panel }, { buttons = { right = true }, pose = lovr.math.newMat4():rotate(-0.1, 0, 1, 0) })
  local fx, _, fz = panel.pose:mul(0, 0, 1, 0)
  expect.near(math.atan2(fx, fz), 0.2, 1e-4, 'horizontal motion turns the panel about the up')
  f:update(
    cursor,
    { panel },
    { buttons = { right = true }, pose = lovr.math.newMat4():rotate(-0.1, 0, 1, 0):rotate(0.05, 1, 0, 0) }
  )
  local _, uy, uz = panel.pose:mul(0, 1, 0, 0)
  expect.truthy(math.abs(uz) > 0.05 and uy < 1, 'vertical motion pitches it')
  expect.near(vector.magnitude(facing.position(panel.pose) - vector.pack(0, 0, -2)), 0, 1e-5, 'in place')
  f:update(cursor, { panel }, {})
  expect.equal(cursor.session, nil, 'the release ends the rotation')
  expect.equal(#f.drops, 1, 'and commits it')
  f:close()
end)

test('a slow rotate drag turns past an assist that snaps its orientation', function()
  local f = fixture()
  -- An assist that snaps the panel's heading to zero within a tenth of a radian, as alignment snapping does to a level
  -- or facing heading.
  f.service:addStage(f.owner, {
    kind = 'assist',
    run = function(_session: any, state: any): any
      local pose = state.pose
      if not pose then
        return state
      end
      local fx, _, fz = pose:mul(0, 0, 1, 0)
      if math.abs(math.atan2(fx, fz)) >= 0.1 then
        return state
      end
      return { pose = facing.place(facing.position(pose), lovr.math.newMat4(), facing.scale(pose)), scale = state.scale }
    end,
  })
  local cursor = f:pointer('mouse', TUNING)
  local panel = f:surface 'panel'
  f:keys { 'rgui' }
  f:update(cursor, { panel }, { buttons = { right = true } })
  f:update(cursor, { panel }, { buttons = { right = true } })
  -- Each step turns the cursor right by a hundredth of a radian, so the panel turns by twice that, within the snap.
  for step = 1, 8 do
    f:update(
      cursor,
      { panel },
      { buttons = { right = true }, pose = lovr.math.newMat4():rotate(-0.01 * step, 0, 1, 0) }
    )
  end
  local fx, _, fz = panel.pose:mul(0, 0, 1, 0)
  expect.near(math.atan2(fx, fz), 0.16, 1e-4, 'the drag accumulates its own turn and leaves the snap')
  f:update(cursor, { panel }, {})
  f:close()
end)

test('the lunette modifier with the wheel changes depth or scale through one coalescing session', function()
  local f = fixture()
  local cursor = f:pointer('mouse', TUNING)
  local panel = f:surface 'panel'
  f:keys { 'lgui' }
  f:update(cursor, { panel }, { scrollY = 1, dt = 1 })
  expect.near(depth(panel), 2 * math.exp(0.1), 1e-4, 'a notch moves the panel by the push scale of its depth')
  expect.equal(#f:matching('scroll', cursor, panel), 0, 'and does not scroll its content')
  expect.equal(cursor.session, nil, 'the cursor stays free')
  f:keys {}
  f:update(cursor, { panel }, { scrollY = 1, dt = 1 })
  expect.near(depth(panel), 2 * math.exp(0.2), 1e-4, 'inside the session the wheel needs no modifier')
  f:keys { 'lgui', 'lshift' }
  f:update(cursor, { panel }, { scrollY = 1, dt = 1 })
  expect.near(panel.width, math.exp(0.1), 1e-4, 'with Shift as well the notch scales the panel')
  f:tick(0.3)
  expect.equal(#f.drops, 0, 'nothing commits within the coalescing interval')
  f:tick(0.3)
  expect.equal(#f.drops, 1, 'the burst commits once after it')
  f:keys {}
  f:update(cursor, { panel }, { scrollY = 1, dt = 1 })
  expect.equal(#f:matching('scroll', cursor, panel), 1, 'after the session the plain wheel scrolls the content')
  f:close()
end)

test('a lunette modifier that host input capture holds grabs like one the desktop window holds', function()
  local f = fixture()
  local cursor = f:pointer('mouse', TUNING)
  local panel = f:surface 'panel'
  f.native.captureKey('lgui', 'press')
  f:update(cursor, { panel }, { buttons = { left = true } })
  expect.truthy(cursor.session, 'the captured modifier drag grabs')
  f:update(cursor, { panel }, {})
  f.native.captureKey('lgui', 'release')
  f:update(cursor, { panel }, { buttons = { left = true } })
  expect.equal(cursor.session, nil, 'after its captured release, a press goes through')
  f:close()
end)

test('Super+Z during a wheel burst commits the burst and reaches its binding', function()
  local f = fixture { entries = { 'bindings' } }
  local observed = f.session:observe(bindings.capability)
  local ran = 0
  assert(observed.service):register(assert(observed.context), {
    name = 'undo-probe',
    title = 'Test',
    description = 'Stands for the undo binding.',
    context = 'always',
    keyboardMouse = { inputs = { { kind = 'key', controls = { 'z' }, modifiers = { 'lunette' } } } },
    run = function(): ()
      ran += 1
    end,
  })
  local cursor = f:pointer('mouse', TUNING)
  local panel = f:surface 'panel'
  f.native.captureKey('lgui', 'press', { super = true })
  f:update(cursor, { panel }, { scrollY = 1, dt = 1 })
  local target = assert(f.service:targetFor(panel))
  local burst = assert(f.service:sessionOf(target), 'the notch starts a burst')
  expect.truthy(burst.keyRouting, 'which holds key routing')
  f.native.captureKey('z', 'press', { super = true })
  expect.falsy(burst.live, 'the chord commits the burst at once')
  expect.equal(#f.drops, 1, 'with one drop')
  expect.equal(ran, 1, 'and then reaches the bindings broker')
  f.native.captureKey('z', 'release', { super = true })
  f.native.captureKey('lgui', 'release')
  f:close()
end)

test(
  'the lunette modifier on a surface that does not move presses nothing, unless the surface has a drag of its own',
  function()
    local f = fixture()
    local cursor = f:pointer('mouse', TUNING)
    local panel = f:surface 'panel'
    panel.grabbable = false
    f:keys { 'lgui' }
    f:update(cursor, { panel }, { buttons = { left = true } })
    f:update(cursor, { panel }, {})
    expect.equal(#f:matching('press', cursor, panel), 0, 'the content receives no press')
    local dragged = 0
    f.service:onEdge(f.owner, {
      run = function(_pointer: any, _input: any, edge: any): ()
        dragged += 1
        edge.consume()
      end,
    })
    f:update(cursor, { panel }, { buttons = { left = true } })
    expect.equal(dragged, 1, 'a later mechanism, such as a handle, still takes it')
    f:close()
  end
)

return test
