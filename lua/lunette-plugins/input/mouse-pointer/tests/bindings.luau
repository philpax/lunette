-- Covers the cursor's bindings: the recenter binding, the wheel's depth over empty space and while a drag payload is
-- carried, and the precision modifier during a manipulation that the mouse drives.
local testing = require '@testing'
local scene = require './support/scene'
local expect = testing.expect
local test = testing.suite()

local ANGULAR = scene.TURN

local function start(state: scene.Scene): ()
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
end

local function yawOf(point: vector?): number
  local got = assert(point, 'the cursor draws')
  return math.atan2(got.x, -got.z)
end

test('the recenter binding moves the cursor to the direction the head faces', function()
  local state = scene.boot()
  start(state)
  scene.move(state, 300, 0, 'capture')
  scene.frame(state)
  expect.near(yawOf(scene.cursor(state)), 300 * ANGULAR, 1e-6, 'the cursor turned right')
  scene.head(state, lovr.math.newMat4():rotate(0.5, 0, 1, 0))
  state.native.captureKey('lgui', 'press', { super = true })
  state.native.captureKey('home', 'press', { super = true })
  state.native.captureKey('home', 'release', { super = true })
  state.native.captureKey('lgui', 'release')
  scene.frame(state)
  expect.near(yawOf(scene.cursor(state)), -0.5, 1e-6, 'the cursor is ahead of the turned head')
  expect.near(vector.magnitude(assert(scene.cursor(state))), 1.5, 1e-6, 'at the depth it had')
  scene.close(state)
end)

test('over empty space only an unmodified wheel changes the cursor depth', function()
  local state = scene.boot()
  local panel = scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2) })
  start(state)
  scene.move(state, 1500, 0, 'capture')
  scene.frame(state)
  local function depth(): number
    return vector.magnitude(assert(scene.cursor(state)))
  end
  local function wheel(notches: number): ()
    state.native.captureMouse { kind = 'wheel', dx = 0, dy = notches }
    scene.frame(state)
  end
  local left, turned = depth(), yawOf(scene.cursor(state))
  wheel(2)
  expect.near(depth(), left * math.exp(0.2), 1e-5, 'two notches push it away')
  expect.near(yawOf(scene.cursor(state)), turned, 1e-6, 'in the same direction')
  state.native.captureKey('lgui', 'press', { super = true })
  wheel(-1)
  expect.near(depth(), left * math.exp(0.2), 1e-5, 'the modified wheel leaves the depth alone')
  expect.equal(#state.notified, 0, 'no notification says that a panel is missing')
  state.native.captureKey('lshift', 'press', { super = true, shift = true })
  wheel(1)
  expect.near(depth(), left * math.exp(0.2), 1e-5, 'the additive modifier also leaves the depth alone')
  state.native.captureKey('lshift', 'release', { super = true })
  state.native.captureKey('lgui', 'release')
  wheel(-60)
  expect.near(depth(), 0.2, 1e-5, 'no nearer than the reach minimum')
  state.native.captureKey('lgui', 'press', { super = true })
  state.native.captureKey('home', 'press', { super = true })
  state.native.captureKey('home', 'release', { super = true })
  state.native.captureKey('lgui', 'release')
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
  expect.near(depth(), 2, 1e-3, 'a panel under the cursor sets the depth')
  expect.falsy(table.find(panel.events, 'scroll'), 'the panel never scrolled')
  scene.close(state)
end)

test('while a drag payload is carried, the wheel moves the cursor nearer and farther instead of scrolling', function()
  local state = scene.boot()
  local panel = scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2) })
  start(state)
  local carrying = state.bindings:enter(state.owner, 'payload', { 'keyboardMouse' })
  state.native.captureMouse { kind = 'wheel', dx = 0, dy = 2 }
  scene.frame(state)
  expect.near(vector.magnitude(assert(scene.cursor(state))), 2 * math.exp(0.2), 1e-5, 'two notches push it away')
  expect.falsy(table.find(panel.events, 'scroll'), 'the panel under it does not scroll')
  scene.move(state, 50, 0, 'capture')
  scene.frame(state)
  local point = assert(scene.cursor(state))
  expect.near(vector.magnitude(point), 2 * math.exp(0.2), 1e-5, 'motion keeps the depth over the panel')
  expect.near(yawOf(point), 50 * ANGULAR, 1e-6, 'and turns as far as elsewhere')
  state.native.captureMouse { kind = 'wheel', dx = 0, dy = -40 }
  scene.frame(state)
  expect.near(vector.magnitude(assert(scene.cursor(state))), 0.2, 1e-5, 'no nearer than the reach minimum')

  scene.frame(state, 4)
  expect.truthy(scene.cursor(state), 'a carried payload keeps the cursor through the idle timeout')

  carrying:dispose()
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
  expect.near(vector.magnitude(assert(scene.cursor(state))), 2 / math.cos(50 * ANGULAR), 1e-4, 'back on the panel')
  state.native.captureMouse { kind = 'wheel', dx = 0, dy = 1 }
  scene.frame(state)
  expect.truthy(table.find(panel.events, 'scroll'), 'and the wheel scrolls it again')
  scene.close(state)
end)

test('the precision modifier slows the cursor only during a manipulation that the mouse drives', function()
  local state = scene.boot()
  local panel = scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2), width = 3 })
  start(state)
  local native = state.native
  native.captureKey('lshift', 'press', { shift = true })
  scene.move(state, 100, 0, 'capture')
  scene.frame(state)
  expect.near(yawOf(scene.cursor(state)), 100 * ANGULAR, 0.005, 'outside a manipulation Shift leaves the speed')
  native.captureKey('lshift', 'release')
  -- The lunette modifier with the primary button grabs the panel, which is a manipulation that the mouse drives.
  native.captureKey('lgui', 'press', { super = true })
  native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  scene.frame(state)
  scene.move(state, 20, 0, 'capture')
  scene.frame(state)
  native.captureKey('lshift', 'press', { super = true, shift = true })
  local before = yawOf(scene.cursor(state))
  scene.move(state, 100, 0, 'capture')
  scene.frame(state)
  expect.near(yawOf(scene.cursor(state)) - before, 100 * ANGULAR * 0.25, 1e-5, 'Shift slows the turn during the grab')
  native.captureKey('lshift', 'release')
  before = yawOf(scene.cursor(state))
  scene.move(state, 100, 0, 'capture')
  scene.frame(state)
  expect.near(yawOf(scene.cursor(state)) - before, 100 * ANGULAR, 1e-5, 'releasing Shift restores the speed')
  local x = panel.pose:getPosition()
  expect.truthy(x > 0.1, 'the grabbed panel follows the cursor')
  native.captureMouse { kind = 'release', x = 0, y = 0, button = 1 }
  native.captureKey('lgui', 'release')
  scene.frame(state)
  scene.close(state)
end)

test('a Shift that chose the manipulation slows the cursor only once it is let go of and pressed again', function()
  local state = scene.boot()
  local panel = scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2), width = 3 })
  start(state)
  local native = state.native
  native.captureKey('lshift', 'press', { shift = true })
  local control = assert(state.interaction:begin(state.owner, {
    target = assert(state.interaction:targetFor(panel :: any)),
    interactor = assert(state.interaction:pointerOf 'mouse'),
    onInput = function() end,
    chosenBy = 'shift',
  }))
  local function turned(): number
    local before = yawOf(scene.cursor(state))
    scene.move(state, 100, 0, 'capture')
    scene.frame(state)
    return yawOf(scene.cursor(state)) - before
  end
  expect.near(turned(), 100 * ANGULAR, 1e-5, 'the Shift that chose it leaves the speed')
  native.captureKey('lshift', 'release')
  expect.near(turned(), 100 * ANGULAR, 1e-5, 'and so does letting go of it')
  native.captureKey('lshift', 'press', { shift = true })
  expect.near(turned(), 100 * ANGULAR * 0.25, 1e-5, 'pressing it again slows the cursor')
  native.captureKey('lshift', 'release')
  control:cancel 'user'
  scene.close(state)
end)

return test
