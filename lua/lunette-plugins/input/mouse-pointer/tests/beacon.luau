-- Covers how the user finds the cursor: the binding that marks it, the trail to a cursor out of view, and the leader, which
-- marks a cursor that the user cannot see.
local testing = require '@testing'
local beacon = require '../private/beacon'
local scene = require './support/scene'
local expect = testing.expect
local test = testing.suite()

local FORWARD = vector.create(0, 0, -1)

local function start(state: scene.Scene): ()
  scene.capture(state)
  scene.move(state, 0, 0, 'capture')
  scene.frame(state)
end

local function chord(state: scene.Scene, key: KeyCode): ()
  local native = state.native
  native.captureKey('lgui', 'press', { super = true })
  native.captureKey(key, 'press', { super = true })
  native.captureKey(key, 'release', { super = true })
  native.captureKey('lgui', 'release')
end

-- What the beacon draws this frame: its rings and the dots of its trail, each with a dark edge.
local function marks(state: scene.Scene): (number, number)
  expect.equal(#state.native.events.reported, 0, 'drawing raises nothing')
  local rings, dots = 0, 0
  for _, call in state.native.events.draw do
    rings += if call[1] == 'torus' then 1 else 0
    dots += if call[1] == 'circle' then 1 else 0
  end
  return rings, dots
end

test('the binding marks a cursor in view with rings alone, for a moment', function()
  local state = scene.boot()
  start(state)
  expect.equal((marks(state)), 0, 'nothing marks the cursor before')
  chord(state, 'f')
  scene.frame(state)
  local rings, dots = marks(state)
  expect.truthy(rings > 0, 'the rings close in on it')
  expect.equal(dots, 0, 'and need no trail')
  scene.frame(state, beacon.SEEN)
  scene.frame(state)
  expect.equal((marks(state)), 0, 'and then leave it')
  scene.close(state)
end)

test('a trail leads to a cursor out of view until the user has looked at it', function()
  local state = scene.boot()
  start(state)
  scene.head(state, lovr.math.newMat4():rotate(1.2, 0, 1, 0))
  chord(state, 'f')
  scene.frame(state)
  local _, dots = marks(state)
  expect.truthy(dots > 4, 'the trail shows')
  scene.frame(state, beacon.SEEN * 2)
  _, dots = marks(state)
  expect.truthy(dots > 4, 'for as long as the user looks elsewhere')
  scene.head(state, lovr.math.newMat4())
  scene.frame(state)
  local rings
  rings, dots = marks(state)
  expect.truthy(rings > 0, 'the rings still show when the user looks')
  expect.equal(dots, 0, 'and the trail has done its work')
  scene.frame(state, beacon.SEEN)
  scene.frame(state)
  expect.equal((marks(state)), 0, 'after a moment they go')
  chord(state, 'f')
  scene.head(state, lovr.math.newMat4():rotate(1.2, 0, 1, 0))
  scene.frame(state, beacon.LIMIT)
  scene.frame(state)
  expect.equal((marks(state)), 0, 'a user who never looks is left alone in the end')
  scene.close(state)
end)

test('the binding shows a cursor that hid while idle, and works before the mouse has moved', function()
  local state = scene.boot { config = { headset = true, idleTimeout = 1 } }
  scene.capture(state)
  chord(state, 'f')
  scene.frame(state)
  expect.truthy(scene.cursor(state), 'the first use makes the cursor')
  scene.frame(state, 8)
  scene.frame(state, 2)
  expect.equal(scene.cursor(state), nil, 'the idle cursor hides')
  chord(state, 'f')
  scene.frame(state)
  expect.truthy(scene.cursor(state), 'and shows again')
  expect.truthy((marks(state)) > 0, 'with the rings')
  scene.close(state)
end)

test('a cursor stays while the user looks for it, and for its whole time once the rings have gone', function()
  local state = scene.boot { config = { headset = true, idleTimeout = 2 } }
  start(state)
  scene.head(state, lovr.math.newMat4():rotate(1.2, 0, 1, 0))
  chord(state, 'f')
  for _ = 1, 4 do
    scene.frame(state, 1)
    expect.truthy(scene.cursor(state), 'the search outlasts the idle timeout')
  end
  scene.head(state, lovr.math.newMat4())
  scene.frame(state, beacon.SEEN)
  scene.frame(state)
  expect.equal((marks(state)), 0, 'the rings have gone')
  scene.frame(state, 1)
  expect.truthy(scene.cursor(state), 'and the cursor is still there to use')
  scene.frame(state, 2)
  expect.equal(scene.cursor(state), nil, 'until it has been idle')
  scene.close(state)
end)

test('the rings close in on the cursor, and stand still with reduced motion', function()
  for _, still in { false, true } do
    local state = scene.boot { reducedMotion = still }
    start(state)
    chord(state, 'f')
    local radii: { number } = {}
    for _ = 1, 3 do
      scene.frame(state, 0.05)
      for _, call in state.native.events.draw do
        if call[1] == 'torus' then
          radii[#radii + 1] = ((call[2] :: any) :: Mat4):getScale()
          break
        end
      end
    end
    expect.equal(#radii, 3, 'the rings show in each frame')
    if still then
      expect.near(radii[3], radii[1], 1e-6, 'a ring keeps its size')
    else
      expect.truthy(radii[1] > radii[2] and radii[2] > radii[3], 'a ring closes in')
    end
    scene.close(state)
  end
end)

test('the leader marks a cursor that is out of view, and leaves one in view alone', function()
  local state = scene.boot()
  start(state)
  chord(state, 'space')
  scene.frame(state)
  expect.equal((marks(state)), 0, 'the user sees the cursor')
  chord(state, 'escape')
  scene.frame(state)
  scene.head(state, lovr.math.newMat4():rotate(1.2, 0, 1, 0))
  scene.frame(state)
  chord(state, 'space')
  scene.frame(state)
  local rings, dots = marks(state)
  expect.truthy(rings > 0 and dots > 0, 'the user is led to it')
  scene.close(state)
end)

test('the trail runs the short way from where the user looks to the cursor, and round a cursor behind', function()
  local toward = vector.normalize(vector.create(1, 0.5, 0))
  local trail = beacon.trail(FORWARD, toward)
  local before = 0
  for index, direction in trail do
    expect.near(vector.magnitude(direction), 1, 1e-5, 'each dot is a direction')
    local angle = vector.angle(FORWARD, direction)
    expect.truthy(angle > before, `dot {index} is farther on`)
    expect.near(angle + vector.angle(direction, toward), vector.angle(FORWARD, toward), 1e-3, 'on the great circle')
    before = angle
  end
  expect.truthy(before > 1, 'it ends near the cursor')
  local aside = vector.create(math.sin(beacon.VIEW * 0.9), 0, -math.cos(beacon.VIEW * 0.9))
  for _, seen in { FORWARD, aside } do
    expect.equal(#beacon.trail(FORWARD, seen), 0, 'a cursor in view needs none')
  end
  for _, forward in { FORWARD, vector.create(1, 0, 0), vector.create(0, 1, 0) } do
    local round = beacon.trail(forward, -forward)
    expect.truthy(#round > 20, 'a cursor straight behind has one')
    for _, direction in round do
      expect.near(vector.magnitude(direction), 1, 1e-5, 'of directions')
    end
  end
end)

return test
