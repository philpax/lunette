-- Covers the world-locked cursor in a headset session: turning the head leaves it in place, captured motion moves it by
-- its deltas, it turns as far on panels as off them and keeps the depth of the panel it left, an occluding panel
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
  scene.move(state, 10, -5, 'capture')
  scene.frame(state)
  near(scene.cursor(state), vector.pack(0.04, 0.02, -2), 1e-4, 'ten counts right and five up, two metres away')
  scene.close(state)
end)

local function directionOf(state: scene.Scene): vector
  return vector.normalize(assert(scene.cursor(state), 'the cursor draws'))
end

test('the same motion turns the cursor as far on any panel as in empty space, slow or fast', function()
  local cases: { { name: string, at: vector?, turned: number? } } = {
    { name = 'empty space' },
    { name = 'a near panel', at = vector.pack(0, 0, -0.8) },
    { name = 'a far panel', at = vector.pack(0, 0, -6) },
    { name = 'a panel turned away', at = vector.pack(0, 0, -2), turned = 0.9 },
  }
  local slowest, fastest = math.huge, 0
  for _, counts in { 1, 8, 40 } do
    local wanted: number? = nil
    for _, case in cases do
      -- The shipped speed.
      local state = scene.boot { config = { speed = {} } }
      if case.at then
        local panel = scene.panel(state, 'ahead', { at = case.at, width = 8, height = 4 })
        panel.pose:rotate(case.turned or 0, 0, 1, 0)
      end
      start(state)
      local before = directionOf(state)
      scene.move(state, counts, 0, 'capture')
      scene.frame(state, 1 / 75)
      local turned = vector.angle(before, directionOf(state))
      local expected = wanted or turned
      wanted = expected
      expect.near(turned / expected, 1, 0.1, `{counts} counts in {case.name}`)
      scene.close(state)
    end
    local each = assert(wanted) / counts
    slowest, fastest = math.min(slowest, each), math.max(fastest, each)
  end
  expect.truthy(fastest > 3 * slowest, 'a fast mouse turns the cursor farther for each count')
end)

test('a key pressed after a slow motion in one frame does not make the motion a fast one', function()
  local turned: { number } = {}
  for _, typed in { false, true } do
    local state = scene.boot { config = { speed = {} } }
    start(state)
    local before = directionOf(state)
    scene.move(state, 2, 0, 'capture')
    if typed then
      state.native.captureKey('a', 'press')
    end
    scene.frame(state, 1 / 75)
    table.insert(turned, vector.angle(before, directionOf(state)))
    scene.close(state)
  end
  expect.near(turned[2] / turned[1], 1, 0.02, 'the cursor turns as far')
end)

test('a cursor that leaves a panel keeps its speed, at the depth of the panel it left', function()
  local state = scene.boot()
  scene.panel(state, 'ahead', { at = vector.pack(0, 0, -2) })
  start(state)
  local depth = vector.magnitude(vector.pack(0.5, 0, -2))
  for index = 1, 40 do
    scene.move(state, 5, 0, 'capture')
    scene.frame(state)
    local yaw = index * 5 * scene.TURN
    local along = vector.pack(math.sin(yaw), 0, -math.cos(yaw))
    expect.truthy(vector.angle(directionOf(state), along) < 0.005, `an even turn at step {index}`)
  end
  expect.near(vector.magnitude(assert(scene.cursor(state))), depth, 0.01, 'past the edge, at its depth')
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
  scene.move(state, 25, 0, 'capture')
  scene.frame(state)
  local right = assert(scene.cursor(state)).x
  panel:setPose(lovr.math.newMat4():translate(0.4, 0.3, -2.5))
  scene.frame(state)
  near(scene.cursor(state), vector.pack(right + 0.4, 0.3, -2.5), 1e-5, 'the cursor stays on its pixel')
  scene.close(state)
end)

return test
