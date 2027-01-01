-- Covers the desktop simulator, whose window shows the head's view: the ray passes through the window's cursor, a
-- manipulation that the window's mouse drives holds the window in relative mode and turns the cursor at its gain, and
-- afterwards the cursor stays where the manipulation left it and closes in on the window's cursor without a jump.
local testing = require '@testing'
local toolkit = require './support/toolkit'
local expect = testing.expect

local test = testing.suite()

local frame = toolkit.frame

local function headPosition(scene: toolkit.Scene): vector
  return vector.pack(scene.state.fixture.native.events.headPose:getPosition())
end

-- The window pixel where the simulator shows a node, for a head that faces -Z without turning.
local function windowPoint(scene: toolkit.Scene, path: string): (number, number)
  local node = assert(scene.state.panel:find(path), `no node at {path}`)
  local offset = vector.pack(node:pose():getPosition()) - headPosition(scene)
  local window = scene.state.fixture.native.events.window
  local left, right, up, down =
    math.tan(window.view[1]), math.tan(window.view[2]), math.tan(window.view[3]), math.tan(window.view[4])
  local tx, ty = offset.x / -offset.z, offset.y / -offset.z
  return (tx + left) / (left + right) * window.width, (up - ty) / (up + down) * window.height
end

-- The cursor's turn to the right of the head's forward direction, from where it draws.
local function cursorYaw(scene: toolkit.Scene): number
  local offset = assert(toolkit.cursorPoint(scene), 'the cursor draws') - headPosition(scene)
  return math.atan2(offset.x, -offset.z)
end

test('in the simulator the ray follows the window cursor, and a click there activates the button', function()
  local scene = toolkit.boot()
  local events = scene.state.fixture.native.events
  events.headsetActive = false
  local x, y = windowPoint(scene, 'go')
  -- The movement is far from the button, so only the absolute position can aim the ray at it.
  lovr.mousemoved(x, y, -500, 400)
  frame(scene)
  local node = assert(scene.state.panel:find 'go')
  local nx, ny = node:pose():getPosition()
  local cursor = assert(toolkit.cursorPoint(scene), 'one cursor')
  expect.near(cursor.x, nx, 0.002, 'the cursor sits on the button horizontally')
  expect.near(cursor.y, ny, 0.002, 'the cursor sits on the button vertically')
  lovr.mousepressed(x, y, 1)
  frame(scene)
  lovr.mousereleased(x, y, 1)
  frame(scene)
  expect.equal(scene.activations, 1, 'the click activates the button')
  expect.equal(events.window.mouseMode, 'normal', 'a click is no manipulation, so the window keeps its cursor')

  -- While something else holds the window's mouse in relative mode, a movement keeps the cursor in the world.
  events.window.mouseMode = 'relative'
  lovr.mousemoved(0, 0, 300, 300)
  frame(scene)
  expect.near(assert(toolkit.cursorPoint(scene)).x, nx, 0.002, 'the cursor stays on the button')
  scene.state.fixture:close()
end)

test('a manipulation in the simulator holds relative mode, Shift slows it, and its end leaves no jump', function()
  local scene = toolkit.boot()
  local events = scene.state.fixture.native.events
  events.headsetActive = false
  local x, y = windowPoint(scene, 'go')
  lovr.mousemoved(x, y, 0, 0)
  frame(scene)
  local start = cursorYaw(scene)
  local originalX = x

  -- The lunette modifier with the primary button grabs the panel.
  events.held.lgui = true
  lovr.mousepressed(x, y, 1)
  frame(scene)
  expect.equal(events.window.mouseMode, 'normal', 'a stationary press starts no manipulation')
  x += 16
  lovr.mousemoved(x, y, 16, 0)
  frame(scene)
  local crossing = cursorYaw(scene)
  expect.equal(events.window.mouseMode, 'relative', 'the manipulation holds the window in relative mode')
  events.held.lshift = true
  lovr.mousemoved(x, y, 40, 0)
  frame(scene)
  local slowed = cursorYaw(scene)
  expect.near(slowed - crossing, 40 * 0.002 * 0.25, 1e-5, 'Shift turns the cursor a quarter of the way')
  events.held.lshift = nil
  lovr.mousemoved(x, y, 40, 0)
  frame(scene)
  local turned = cursorYaw(scene)
  expect.near(turned - slowed, 40 * 0.002, 1e-5, 'and releasing it restores the speed')

  lovr.mousereleased(x, y, 1)
  events.held.lgui = nil
  frame(scene)
  expect.equal(events.window.mouseMode, 'normal', 'the window gets its cursor back')
  -- The window's cursor reappears where it was when relative mode began.
  lovr.mousemoved(x, y, 0, 0)
  frame(scene)
  expect.near(cursorYaw(scene), turned, 1e-4, 'the cursor stays where the manipulation left it')
  lovr.mousemoved(x + 20, y, 20, 0)
  frame(scene)
  local closer = cursorYaw(scene)
  expect.truthy(closer > turned, 'it moves with the window cursor')
  for step = 1, 12 do
    lovr.mousemoved(x + 20 + step * 20, y, 20, 0)
    lovr.mousemoved(x + step * 20, y, -20, 0)
  end
  lovr.mousemoved(originalX, y, 0, 0)
  frame(scene)
  expect.near(cursorYaw(scene), start, 1e-3, 'and closes in on the window cursor as it moves')
  scene.state.fixture:close()
end)

test('a head turn or captured motion in the simulator leaves the cursor where it is at the next window move', function()
  local scene = toolkit.boot()
  local events = scene.state.fixture.native.events
  events.headsetActive = false
  local x, y = windowPoint(scene, 'go')
  lovr.mousemoved(x, y, 0, 0)
  frame(scene)
  local before = assert(toolkit.cursorPoint(scene), 'the cursor draws')

  -- The simulator's own controls turn the head without the mouse.
  events.headPose:set(lovr.math.newMat4():rotate(0.2, 0, 1, 0))
  frame(scene)
  local turned = assert(toolkit.cursorPoint(scene), 'the cursor draws')
  expect.near(vector.magnitude(turned - before), 0, 1e-6, 'the head turn leaves the cursor in the world')
  lovr.mousemoved(x + 1, y, 1, 0)
  frame(scene)
  local moved = assert(toolkit.cursorPoint(scene), 'the cursor draws')
  expect.near(vector.magnitude(moved - turned), 0, 1e-4, 'and so does the next window move')

  local native = scene.state.fixture.native
  native.changeCapture { change = 'started', state = 'active', source = 'evdev' }
  native.captureMouse { kind = 'move', x = 0, y = 0, dx = 30, dy = 0 }
  frame(scene)
  local captured = assert(toolkit.cursorPoint(scene), 'the cursor draws')
  expect.truthy(vector.magnitude(captured - moved) > 0.01, 'captured motion moves the cursor')
  lovr.mousemoved(x + 2, y, 1, 0)
  frame(scene)
  local after = assert(toolkit.cursorPoint(scene), 'the cursor draws')
  expect.near(vector.magnitude(after - captured), 0, 1e-4, 'the window move keeps the cursor where capture left it')
  scene.state.fixture:close()
end)

return test
