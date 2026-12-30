-- Covers the mouse's coarse gestures: a titlebar drag and a lunette-modifier drag anywhere grab and hold key routing,
-- the wheel is the depth axis inside the grab whatever modifiers are held, a lunette-modifier secondary drag rotates,
-- the lunette modifier with the wheel changes the depth or the scale of the panel under the cursor through one
-- coalescing session, and a modifier that host input capture holds counts as held.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local bindings = require '@lunette-contracts/bindings'
local selectionContract = require '@lunette-contracts/selection'
local surfacesContract = require '@lunette-contracts/surfaces'
local historyContract = require '@lunette-contracts/history'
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
    expect.equal(cursor.session, nil, 'the press waits for motion beyond the dead zone')
    f:update(cursor, { panel }, { buttons = { left = true }, x = 0.3 })
    expect.truthy(cursor.session, 'the lunette modifier drag grabs')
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
  f:update(cursor, { panel }, { buttons = { left = true }, x = 0.3 })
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

local function selectedFixture(): (
  fixture.Fixture,
  selectionContract.Service,
  { fixture.Surface },
  historyContract.Service
)
  local f = fixture { entries = { 'surfaces', 'selection', 'history' } }
  local offered = f.session:observe(surfacesContract.capability)
  local panels: { fixture.Surface } = {}
  assert(offered.service):offer(assert(offered.context), {
    name = 'grab-test-panels',
    list = function(): { surfacesContract.Surface }
      return panels :: any
    end,
  })
  return f,
    assert(f.session:observe(selectionContract.capability).service),
    panels,
    assert(f.session:observe(historyContract.capability).service)
end

test('modified clicks change selection on release and modified drags leave it alone', function()
  local f, selection, panels, history = selectedFixture()
  local cursor = f:pointer('mouse', { grabDeadZone = 0.02 })
  local a, b = f:surface 'a', f:surface 'b'
  a.selectable, b.selectable = true, true
  a.placementKey, b.placementKey = 'grab-a', 'grab-b'
  panels[1], panels[2] = a, b
  local first, second = assert(f.service:targetFor(a)), assert(f.service:targetFor(b))
  f:keys { 'lgui' }
  f:update(cursor, { a }, { buttons = { left = true } })
  expect.equal(#selection:targets(), 0, 'a press does not select')
  f:update(cursor, { a }, { buttons = { left = true }, x = 0.01 })
  expect.equal(cursor.session, nil, 'motion within the dead zone does not start a drag')
  f:keys {}
  f:update(cursor, { a }, { x = 0.01 })
  expect.equal(selection:targets()[1], first, 'release completes the click with the press modifiers')
  f:keys { 'lgui', 'lshift' }
  f:update(cursor, { b }, { buttons = { left = true } })
  f:update(cursor, { b }, {})
  expect.truthy(selection:selected(second), 'an additive click selects the second panel')
  f:update(cursor, {}, { buttons = { left = true } })
  f:update(cursor, {}, {})
  expect.equal(#selection:targets(), 2, 'an additive click on empty space leaves selection alone')

  local group = assert(selection:toolTarget())
  f:update(cursor, { b }, { buttons = { left = true } })
  f:update(cursor, { b }, { buttons = { left = true }, x = 0.2 })
  expect.equal(
    cursor.session and cursor.session.target,
    group,
    'the same modifiers drag the group beyond the dead zone'
  )
  expect.near((a.pose:getPosition()), 0.2, 1e-4, 'the first crossing sample moves the other panel')
  expect.near((b.pose:getPosition()), 0.2, 1e-4, 'the first crossing sample moves the pressed panel')
  f:update(cursor, { b }, {})
  expect.equal(selection:toolTarget(), group, 'the drag preserves selection')
  expect.equal(#f.drops, 2, 'the release drops both panels')
  expect.equal(#history:view().entries, 1, 'the drag records one undo entry')
  expect.equal(#f:matching('press', cursor), 0, 'the content receives neither click nor drag')

  f:keys { 'lgui' }
  f:update(cursor, {}, { buttons = { left = true } })
  f:update(cursor, {}, {})
  expect.equal(#selection:targets(), 0, 'a plain Super click on empty space clears selection')
  f:close()
end)

test('grip, trigger, pinch, and titlebar drags grab a selected panel as part of its group', function()
  local f, selection = selectedFixture()
  local a, b, other = f:surface 'a', f:surface 'b', f:surface 'other'
  local titlebar = f:surface 'titlebar'
  function titlebar:triggerGrabs(): boolean
    return true
  end
  function titlebar:grabTarget(): fixture.Surface
    return a
  end
  assert(selection:replace { assert(f.service:targetFor(a)), assert(f.service:targetFor(b)) })
  local group = assert(selection:toolTarget())
  local controller, hand, cursor = f:pointer(), f:pointer 'hand', f:pointer 'mouse'
  f:update(controller, { a, b }, { grip = true })
  expect.equal(controller.session and controller.session.target, group, 'grip takes the group')
  f:update(controller, { a, b }, {})
  for _, pointer in { controller, hand, cursor } do
    f:update(pointer, { titlebar, a, b }, { buttons = { left = true } })
    expect.equal(pointer.session and pointer.session.target, group, `titlebar grab with {pointer.kind} takes the group`)
    f:update(pointer, { titlebar, a, b }, {})
  end
  f:update(controller, { other, a, b }, { grip = true })
  expect.equal(controller.session and controller.session.target.surface, other, 'an unselected panel grabs alone')
  f:update(controller, { other, a, b }, {})
  f:close()
end)

test('a grip in Select panels mode takes over from a held trigger and two grips scale the group', function()
  local f, selection = selectedFixture()
  local a, b = f:surface 'a', f:surface 'b'
  a.selectable, b.selectable = true, true
  a.pose:translate(-1, 0, 0)
  b.pose:translate(1, 0, 0)
  assert(selection:replace { assert(f.service:targetFor(a)), assert(f.service:targetFor(b)) })
  selection:setMode(true)
  local first, second = f:pointer(), f:pointer()
  f:update(first, { a, b }, { buttons = { left = true } })
  expect.equal(first.session, nil, 'the trigger alone is a selection press')
  f:update(first, { a, b }, { buttons = { left = true }, grip = true })
  local session = assert(first.session)
  f:update(second, { b, a }, { grip = true, pose = lovr.math.newMat4():translate(1, 0, 0) })
  expect.equal(second.session, session, 'a grip on the other member joins the group')
  f:update(second, { b, a }, { grip = true, pose = lovr.math.newMat4():translate(2, 0, 0) })
  expect.near(a.width, 2, 1e-5)
  expect.near(b.width, 2, 1e-5)
  expect.near((a.pose:getPosition()), -2, 1e-5)
  expect.near((b.pose:getPosition()), 2, 1e-5)
  f:update(first, { a, b }, {})
  f:update(second, { a, b }, {})
  expect.equal(#selection:targets(), 2, 'the trigger release did not toggle membership')
  expect.equal(#f.drops, 2)
  f:close()
end)

test('wheel depth and scale over a selected member use one group burst', function()
  local f, selection = selectedFixture()
  local a, b = f:surface 'a', f:surface 'b'
  a.pose:translate(-1, 0, 0)
  b.pose:translate(1, 0, 0)
  assert(selection:replace { assert(f.service:targetFor(a)), assert(f.service:targetFor(b)) })
  local cursor = f:pointer('mouse', TUNING)
  f:keys { 'lgui' }
  f:update(cursor, { a, b }, { scrollY = 1 })
  expect.near(depth(a), 2 * math.exp(0.1), 1e-5)
  expect.near(depth(b), depth(a), 1e-5)
  f:keys { 'lgui', 'lshift' }
  f:update(cursor, { b, a }, { scrollY = 1 })
  expect.truthy(a.width > 1)
  expect.near(b.width, a.width, 1e-5)
  f:tick(0.6)
  expect.equal(#f.drops, 2, 'both members drop in one commit')
  f:close()
end)

test('empty-space drags move the selection or every eligible panel and wheel misses move neither', function()
  local f, selection, panels = selectedFixture()
  local cursor = f:pointer('mouse', TUNING)
  local a, b, locked = f:surface 'a', f:surface 'b', f:surface 'locked'
  a.selectable, b.selectable, locked.selectable = true, true, true
  locked.transformLocked = true
  panels[1], panels[2], panels[3] = a, b, locked
  assert(selection:select(assert(f.service:targetFor(a))))
  f:keys { 'lgui' }
  f:update(cursor, {}, { scrollY = 1 })
  f:keys { 'lgui', 'lshift' }
  f:update(cursor, {}, { scrollY = 1 })
  expect.equal(a.moves, 0, 'empty Super+wheel does not change depth')
  expect.equal(a.width, 1, 'empty Super+Shift+wheel does not change scale')

  f:keys { 'lgui' }
  f:update(cursor, {}, { buttons = { left = true } })
  f:update(cursor, {}, { buttons = { left = true }, x = 0.2 })
  expect.equal(cursor.session and cursor.session.target, selection:toolTarget(), 'empty drag takes the selection')
  f:update(cursor, { a }, {})
  expect.near((a.pose:getPosition()), 0.2, 1e-4)
  expect.equal(b.moves, 0, 'the unselected panel stays put')
  selection:clear()

  f:update(cursor, {}, { buttons = { left = true } })
  f:update(cursor, {}, { buttons = { left = true }, x = 0.3 })
  f:update(cursor, {}, {})
  expect.near((a.pose:getPosition()), 0.5, 1e-4)
  expect.near((b.pose:getPosition()), 0.3, 1e-4, 'without a selection both movable panels move')
  expect.equal(locked.moves, 0, 'the locked panel is excluded')
  expect.equal(#selection:targets(), 0, 'the transient group does not select its members')
  f:close()
end)

test('empty secondary drag pivots even one eligible panel about the head', function()
  local f, selection, panels = selectedFixture()
  local cursor = f:pointer('mouse', TUNING)
  local a = f:surface 'a'
  a.selectable, panels[1] = true, a
  local head = vector.pack(0, 0, 0.5)
  f:head(lovr.math.newMat4():translate(head))
  f:keys { 'lgui' }
  f:update(cursor, {}, { buttons = { right = true } })
  expect.truthy(cursor.session, 'secondary drag starts immediately')
  f:update(cursor, {}, { buttons = { right = true }, pose = lovr.math.newMat4():rotate(-0.1, 0, 1, 0) })
  f:update(cursor, {}, {})
  local wanted = head + vector.pack(-2.5 * math.sin(0.2), 0, -2.5 * math.cos(0.2))
  expect.near(vector.magnitude(facing.position(a.pose) - wanted), 0, 1e-4, 'the position orbits the head')
  expect.equal(#selection:targets(), 0)
  expect.equal(#f.drops, 1, 'the panel drops on release')
  f:close()
end)

return test
