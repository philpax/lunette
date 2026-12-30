-- Covers the world-locked cursor in a headset session: turning the head leaves it in place, captured motion moves it by
-- its deltas, it moves by pixels on near and far panels and keeps the depth of the panel it left, an occluding panel
-- takes it, and a panel that moves carries it.
local testing = require '@testing'
local scene = require './support/scene'
local expect = testing.expect
local test = testing.suite()

local function near(actual: vector?, wanted: vector, tolerance: number, context: string): ()
  local got = assert(actual, context .. ': the cursor draws')
  expect.near(vector.magnitude(got - wanted), 0, tolerance, context)
end

-- Captures input and makes the pointer, whose cursor starts ahead of the head.
local function start(state: scene.Scene): ()
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
end

test('turning the head leaves the cursor where it is in the world, on a panel and off panels', function()
  local state = scene.boot()
  local panel = scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2) })
  start(state)
  near(scene.cursor(state), vector.pack(0, 0, -2), 1e-5, 'the cursor starts on the panel ahead')
  scene.head(state, lovr.math.newMat4():rotate(0.6, 0, 1, 0))
  scene.frame(state)
  near(scene.cursor(state), vector.pack(0, 0, -2), 1e-5, 'a turned head leaves it on the panel')
  panel.dead = true
  scene.frame(state)
  near(scene.cursor(state), vector.pack(0, 0, -2), 1e-5, 'off panels at the depth of the panel it left')
  scene.head(state, lovr.math.newMat4():rotate(-0.4, 1, 0, 0))
  scene.frame(state)
  near(scene.cursor(state), vector.pack(0, 0, -2), 1e-5, 'and a pitched head leaves it there too')
  scene.close(state)
end)

test('captured motion moves the cursor by its deltas, not by the summed position', function()
  local state = scene.boot()
  scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2) })
  start(state)
  scene.move(state, 100, -50, 'capture')
  scene.frame(state)
  near(scene.cursor(state), vector.pack(0.1, 0.05, -2), 1e-5, 'a hundred pixels right and fifty up')
  scene.close(state)
end)

test('on near and far panels the cursor moves the same pixels, and the pixel gain scales them', function()
  for _, case in { { -0.8, 1 }, { -6, 1 }, { -2, 2 } } do
    local state = scene.boot { config = { pixelGain = case[2] } }
    scene.panel(state, 'ahead', { at = vector.pack(0, 0, case[1]), width = 2, height = 1 })
    start(state)
    scene.move(state, 40, 0, 'capture')
    scene.frame(state)
    local label = `at {-case[1]} metres with a gain of {case[2]}`
    near(scene.cursor(state), vector.pack(0.04 * case[2], 0, case[1]), 1e-5, label)
    scene.close(state)
  end
end)

test('a cursor that leaves a panel turns at the angular gain at the depth of the panel it left', function()
  local state = scene.boot()
  scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2) })
  start(state)
  scene.move(state, 600, 0, 'capture')
  scene.frame(state)
  local edge = vector.pack(0.5, 0, -2)
  local yaw = math.atan2(0.5, 2) + 100 * 0.002
  near(
    scene.cursor(state),
    vector.pack(math.sin(yaw), 0, -math.cos(yaw)) * vector.magnitude(edge),
    1e-4,
    'past the edge'
  )
  scene.move(state, -100, 0, 'capture')
  scene.frame(state)
  near(scene.cursor(state), edge, 1e-4, 'and back to the edge without a jump')
  scene.close(state)
end)

test('a panel that comes between the head and the cursor takes the cursor, its hover, and its press', function()
  local state = scene.boot()
  local back = scene.panel(state, 'back', { at = vector.pack(0, 0, -3) })
  start(state)
  expect.truthy(table.find(back.events, 'enter'), 'the panel ahead is hovered')
  local front = scene.panel(state, 'front', { at = vector.pack(0.3, 0, -1) })
  scene.frame(state)
  near(scene.cursor(state), vector.pack(0, 0, -1), 1e-5, 'the cursor lands on the occluding panel')
  table.clear(front.events)
  state.native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
  scene.frame(state)
  expect.truthy(table.find(front.events, 'press'), 'which takes the press')
  state.native.captureMouse { kind = 'release', x = 0, y = 0, button = 1 }
  scene.frame(state)
  front.dead = true
  scene.frame(state)
  scene.frame(state)
  near(scene.cursor(state), vector.pack(0, 0, -3), 1e-5, 'when it goes, the cursor lands on the panel behind')
  scene.close(state)
end)

test(
  'a head that moves during a drag moves neither the panel nor the cursor, and the end leaves the cursor there',
  function()
    local state = scene.boot()
    local panel = scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2), width = 3 })
    start(state)
    local native = state.native
    native.captureKey('lgui', 'press', { super = true })
    native.captureMouse { kind = 'press', x = 0, y = 0, button = 1 }
    scene.frame(state)
    scene.move(state, 100, 0, 'capture')
    scene.frame(state)
    local cursor, place = assert(scene.cursor(state)), vector.pack(panel.pose:getPosition())
    expect.truthy(place.x > 0.1, 'the drag moves the panel')
    scene.head(state, lovr.math.newMat4():translate(0.2, -0.1, -0.3):rotate(0.4, 0, 1, 0))
    scene.frame(state, 1 / 60)
    near(scene.cursor(state), cursor, 1e-5, 'the cursor stays')
    near(vector.pack(panel.pose:getPosition()), place, 1e-5, 'and so does the panel')
    native.captureMouse { kind = 'release', x = 0, y = 0, button = 1 }
    native.captureKey('lgui', 'release')
    scene.frame(state)
    scene.frame(state)
    near(scene.cursor(state), cursor, 1e-4, 'the end of the drag leaves the cursor where it was')
    scene.close(state)
  end
)

test('a panel that another interactor moves carries the cursor with it', function()
  local state = scene.boot()
  local panel = scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2) })
  start(state)
  scene.move(state, 100, 0, 'capture')
  scene.frame(state)
  panel:setPose(lovr.math.newMat4():translate(0.4, 0.3, -2.5))
  scene.frame(state)
  near(scene.cursor(state), vector.pack(0.5, 0.3, -2.5), 1e-5, 'the cursor stays on its pixel')
  scene.close(state)
end)

return test
