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
  expect.equal(#beacon.trail(FORWARD, FORWARD), 0, 'a cursor straight ahead needs none')
  for _, forward in { FORWARD, vector.create(0, 1, 0) } do
    local round = beacon.trail(forward, -forward)
    expect.truthy(#round > 20, 'a cursor straight behind has one')
    for _, direction in round do
      expect.truthy(direction == direction, 'of finite directions')
    end
  end
end)

return test
