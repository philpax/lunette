-- Covers the handles plugin with window and monitor panels: an edge drag by controller, a corner drag by a hand's
-- pinch, and a scale drag by the mouse each start a session that the release commits, a resize enters the history once
-- the client commits it, a monitor mirror offers only its scale handle, and a hidden or transform-locked panel has no
-- frame.
local testing = require '@testing'
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local history = require '@lunette-contracts/history'
local surfaces = require '@lunette-contracts/surfaces'
local expect = testing.expect
local test = testing.suite()

type Environment = {
  session: testing.Session,
  native: testing.Native,
  panels: panelsContract.Service,
  owner: testing.Context,
  service: interaction.Service,
  pointers: testing.Context,
  offered: surfaces.Service,
  history: history.Service,
  close: () -> (),
}

-- The frame's thickness at a panel one metre from the head, at the default angle of one degree.
local BAND = math.tan(math.rad(1))

local function start(): Environment
  local native = testing.native()
  native.events.headPose:set(lovr.math.newMat4())
  local seat = lunette.newSeat { name = 'handles' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local session = testing.boot({
    'frame',
    'theme',
    'panels',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    'history',
    'desktop/handles',
  }, { native = native })
  local panels = session:observe(panelsContract.capability)
  local observed = session:observe(interaction.capability)
  local offers = session:observe(surfaces.capability)
  -- The panels are offered for pointing as the desktop renderer offers them.
  session:use(plugin.consumer<<{}, {}>>({
    name = 'testing/handles-panels',
    requires = { surfaces.capability, panelsContract.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      local service: surfaces.Service = context:require(surfaces.capability)
      local registry: panelsContract.Service = context:require(panelsContract.capability)
      service:offer(context, {
        name = 'handles-panels',
        list = function(): { interaction.Surface }
          return (registry:all() :: any) :: { interaction.Surface }
        end,
      })
    end,
  }).definition)
  return {
    session = session,
    native = native,
    panels = assert(panels.service),
    owner = assert(panels.context),
    service = assert(observed.service),
    pointers = assert(observed.context),
    offered = assert(offers.service),
    history = assert(session:observe(history.capability).service),
    close = function(): ()
      seat:destroy()
      session:close()
    end,
  }
end

-- A window of 800 by 600 logical pixels, 0.8 m wide, one metre ahead of the head.
local function window(env: Environment, id: number): (panelsContract.Panel, testing.Window)
  local source = env.native.newWindow(id)
  source.width, source.height = 800, 600
  local panel = env.panels:fromWindow(env.owner, source, {
    pose = lovr.math.newMat4():translate(0, 0, -1),
    width = 0.8,
  })
  env.session:update(0.016)
  return panel, source
end

-- An input whose ray runs straight ahead from a point in the plane of the head.
local function aim(x: number, y: number, pressed: boolean): interaction.Input
  return {
    origin = vector.create(x, y, 0),
    direction = vector.create(0, 0, -1),
    pose = lovr.math.newMat4():translate(x, y, 0),
    buttons = { left = pressed },
    grip = false,
    dt = 0.016,
  }
end

-- Hovers the point, presses there, drags by the offset, and releases.
local function drag(env: Environment, pointer: interaction.Pointer, x: number, y: number, dx: number, dy: number): ()
  local all = env.offered:all()
  pointer:update(aim(x, y, false), all)
  pointer:update(aim(x, y, true), all)
  expect.truthy(pointer.session, 'the press on the handle starts a session')
  pointer:update(aim(x + dx, y + dy, true), all)
end

local function release(env: Environment, pointer: interaction.Pointer, x: number, y: number): ()
  pointer:update(aim(x, y, false), env.offered:all())
end

-- The last size requested of the window.
local function requested(source: testing.Window): string
  local last = source.requests[#source.requests]
  return if last then last.width .. 'x' .. last.height else 'nothing'
end

test(
  'a controller drag of an edge resizes one dimension, and the history records the size the client commits',
  function()
    local env = start()
    local panel, source = window(env, 1)
    local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
    local x = 0.4 + BAND / 2
    drag(env, pointer, x, 0, 0.05, 0.02)
    expect.equal(requested(source), '900x600', 'the right edge widens by twice its travel at the kept density')
    release(env, pointer, x + 0.05, 0.02)
    expect.falsy(pointer.session, 'the release commits')
    source.width, source.height = 900, 600
    env.panels:update()
    env.session:update(0.016)
    expect.near(panel.width, 0.9, 1e-12, 'the panel follows the committed size at the kept density')
    local entries = env.history:view().entries
    expect.equal(#entries, 1, 'the resize enters the history')
    expect.equal(entries[1].label, 'resize Fixture window')
    expect.equal(env.history:undo().kind, 'applied', 'undo applies the resize')
    expect.equal(requested(source), '800x600', 'and requests the earlier size')
    env.close()
  end
)

test("a hand's pinch on a corner resizes both dimensions", function()
  local env = start()
  local _, source = window(env, 2)
  local pointer = env.service:newPointer(env.pointers, { kind = 'hand' })
  local x, y = -0.4 - BAND / 2, 0.3 + BAND / 2
  drag(env, pointer, x, y, -0.05, 0.05)
  expect.equal(requested(source), '900x700', 'the top-left corner grows both dimensions')
  release(env, pointer, x - 0.05, y + 0.05)
  expect.falsy(pointer.session, 'releasing the pinch commits')
  env.close()
end)

test('a mouse drag of the scale handle scales the panel and keeps its content size', function()
  local env = start()
  local panel, source = window(env, 3)
  local pointer = env.service:newPointer(env.pointers, { kind = 'mouse' })
  -- The handle's centre lies one thickness and one radius beyond the corner along each axis.
  local offset = BAND + BAND * 1.25
  local x, y = 0.4 + offset, -0.3 - offset
  drag(env, pointer, x, y, x * 0.5, y * 0.5)
  local session = assert(pointer.session)
  expect.truthy(session.keyRouting, 'a mouse drag holds key routing')
  expect.near(panel.width, 0.8 * 1.5, 1e-6, 'the panel scales by the ratio of distances from its centre')
  expect.equal(#source.requests, 0, 'a scale requests no content size')
  release(env, pointer, x * 1.5, y * 1.5)
  expect.equal(panel.contentWidth, 800, 'the content size is kept')
  local after = env.history:view().entries[1].changes[1].after :: { [string]: unknown }
  expect.equal(after.contentSize, nil, 'a scale records no content size')
  env.close()
end)

test('a monitor mirror offers its scale handle and no resize handles', function()
  local env = start()
  local monitor = env.native.newMonitor 'mirror'
  monitor.logicalWidth, monitor.logicalHeight = 1600, 1200
  env.panels:fromMonitor(env.owner, monitor, { pose = lovr.math.newMat4():translate(0, 0, -1), width = 0.8 })
  env.session:update(0.016)
  local pointer = env.service:newPointer(env.pointers, { kind = 'controller' })
  local all = env.offered:all()
  pointer:update(aim(0.4 + BAND / 2, 0, false), all)
  pointer:update(aim(0.4 + BAND / 2, 0, true), all)
  expect.falsy(pointer.session, 'the edge of a mirror is no handle')
  pointer:update(aim(0, 0, false), all)
  local offset = BAND + BAND * 1.25
  drag(env, pointer, 0.4 + offset, -0.3 - offset, 0.1, -0.1)
  release(env, pointer, 0.5 + offset, -0.4 - offset)
  table.clear(env.native.events.draw)
  env.session:draw()
  local capsules, spheres = 0, 0
  for _, call in env.native.events.draw do
    if call[1] == 'capsule' then
      capsules += 1
    elseif call[1] == 'sphere' then
      spheres += 1
    end
  end
  expect.equal(capsules, 0, 'a mirror draws no resize edges')
  expect.equal(spheres, 1, 'and draws its scale handle')
  env.close()
end)

test('a hidden or transform-locked panel has no frame, and a shown one draws its edges', function()
  local env = start()
  local panel = window(env, 4)
  local function frames(): number
    local count = 0
    for _, surface in env.offered:all() do
      if surface.setPose == nil then
        count += 1
      end
    end
    return count
  end
  expect.equal(frames(), 1, 'a shown panel has a frame')
  table.clear(env.native.events.draw)
  env.session:draw()
  local capsules = 0
  for _, call in env.native.events.draw do
    if call[1] == 'capsule' then
      capsules += 1
    end
  end
  expect.equal(capsules, 4, 'a flat frame draws its four edges')
  panel:setTransformLocked(env.owner, true)
  env.session:update(0.016)
  expect.equal(frames(), 0, 'a transform-locked panel has none')
  panel:setTransformLocked(env.owner, false)
  local hiding = panel:setHidden(env.owner, true)
  env.session:update(0.016)
  expect.equal(frames(), 0, 'a hidden panel has none')
  hiding:dispose()
  env.close()
end)

return test
