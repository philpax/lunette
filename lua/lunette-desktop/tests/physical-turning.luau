-- Turning a panel in place and to the user while the mouse drags it on the shipped desktop.
local testing = require '@testing'
local physical = require './support/physical'
local facing = require '@lunette-plugins/manipulation/facing'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot()
local panel = f.panels.window

local function angles(): (number, number, number)
  local yaw, pitch, roll = facing.angles(facing.orientation(panel.pose))
  return math.deg(yaw), math.deg(pitch), math.deg(roll)
end

local function away(from: vector): number
  return vector.magnitude(physical.position(f, 'window') - from)
end

local function grab(): ()
  physical.titlebar(f, 'window')
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, 40, -20)
end

local function drop(): ()
  physical.button(f, 1, false)
  physical.step()
end

test('E turns a dragged panel where it is, and the drag goes on from there', function()
  grab()
  local place = physical.position(f, 'window')
  local yaw, pitch = angles()
  physical.press(f, 'e')
  physical.step()
  for _ = 1, 10 do
    physical.move(f, 20, 10)
  end
  -- Alignment snapping may pull the panel the rest of the way to what it was near.
  expect.near(away(place), 0, 5e-3, 'the panel stays in its place')
  local turned, pitched = angles()
  expect.near(turned - yaw, math.deg(200 * 0.003), 0.5, 'its front follows the mouse to the right')
  expect.near(pitched - pitch, math.deg(100 * 0.003), 0.5, 'and down')
  physical.release(f, 'e')
  physical.step()
  expect.near(away(place), 0, 5e-3, 'letting go of E moves nothing')
  expect.near((angles()), turned, 0.1, 'and turns nothing')
  physical.move(f, 30, 0)
  expect.truthy(away(place) > 0.01, 'the mouse moves the panel again')
  drop()
  expect.equal(physical.received(f), '', 'the window receives no key')
end)

test('Shift rounds the angles while E turns the panel, and letting go of Shift frees them', function()
  grab()
  physical.press(f, 'e')
  physical.step()
  physical.move(f, 90, 20)
  physical.press(f, 'lshift')
  physical.move(f, 1, 0)
  for index, angle in { angles() } do
    expect.near(angle - 45 * math.round(angle / 45), 0, 0.01, `angle {index} is even`)
  end
  physical.release(f, 'lshift')
  physical.move(f, 1, 0)
  local yaw = angles()
  expect.truthy(math.abs(yaw - 45 * math.round(yaw / 45)) > 0.5, 'the free turn is not lost')
  physical.release(f, 'e')
  drop()
end)

test('F turns a dragged panel to the user, also during a turn', function()
  for _, during in { false, true } do
    grab()
    physical.press(f, 'e')
    physical.step()
    physical.move(f, 200, 60)
    if not during then
      physical.release(f, 'e')
      physical.step()
    end
    local place = physical.position(f, 'window')
    physical.chord(f, 'f')
    local x, y, z = panel.pose:mul(0, 0, 1, 0)
    local toUser = vector.normalize(vector.create(0, 1.5, 0) - place)
    expect.near(vector.dot(vector.normalize(vector.pack(x, y, z)), toUser), 1, 1e-3, 'its front points at the head')
    expect.near(away(place), 0, 5e-3, 'where it was')
    if during then
      physical.release(f, 'e')
    end
    drop()
  end
  physical.close(f)
end)

return test
