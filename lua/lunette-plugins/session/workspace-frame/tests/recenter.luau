-- Covers the frames a recenter computes from one head sample, with and without the lying-down setting.
local testing = require '@testing'
local recenter = require '../private/recenter'
local expect = testing.expect
local test = testing.suite()

local function head(x: number, y: number, z: number, yaw: number, pitch: number, roll: number?): Mat4
  return lovr.math.newMat4():translate(x, y, z):rotate(yaw, 0, 1, 0):rotate(pitch, 1, 0, 0):rotate(roll or 0, 0, 0, 1)
end

local function same(actual: Mat4, expected: Mat4, label: string): ()
  local wanted = { expected:unpack(true) }
  for index, value in { actual:unpack(true) } do
    expect.near(value, wanted[index], 1e-5, `{label}, component {index}`)
  end
end

local function heading(frame: Mat4): number
  local x, _, z = frame:mul(0, 0, -1, 0)
  return math.atan2(-x, -z)
end

local function turn(from: number, to: number): number
  return (to - from + math.pi) % (2 * math.pi) - math.pi
end

test('the gravity frame takes the head yaw and horizontal position and keeps the floor', function()
  for _, yaw in { 0, 0.7, -2.5 } do
    local frame = recenter.gravity(head(1.2, 1.65, -0.4, yaw, 0, 0.3))
    local up = vector.pack(frame:mul(0, 1, 0, 0))
    expect.near(up.y, 1, 1e-6, 'up stays gravity up despite roll')
    same(frame, lovr.math.newMat4():translate(1.2, 0, -0.4):rotate(yaw, 0, 1, 0), `the frame at yaw {yaw}`)
  end
end)

test('the heading turns continuously to where the view would level out as the head nears vertical', function()
  for _, pitch in { -math.pi / 2, math.pi / 2 } do
    expect.near(turn(heading(recenter.gravity(head(0, 1.6, 0, 0.4, pitch))), 0.4), 0, 1e-5, 'straight up or down')
  end
  local previous: number? = nil
  for _, degrees in { 89.8, 89.85, 89.9, 89.95, 90 } do
    local current = heading(recenter.gravity(head(0, 0.5, 0, 0.4, math.rad(degrees), 0.3)))
    if previous then
      expect.near(turn(previous, current), 0, 1e-3, `no jump or noise at {degrees} degrees of pitch with roll`)
    end
    previous = current
  end
end)

test('the lying-down frame takes the head orientation, an eye height below the head along its up', function()
  local sample = head(0.3, 0.6, 0.2, 1.1, 1.4, 0.2)
  local frame = recenter.lyingDown(sample, 1.6)
  local ahead = vector.pack(frame:mul(0, 1.6, -1, 1))
  local expected = vector.pack(sample:mul(0, 0, -1, 1))
  expect.near(vector.magnitude(ahead - expected), 0, 1e-5, 'a frame point at eye height, a metre ahead, is on the view')
  local up = vector.pack(frame:mul(0, 1, 0, 0))
  expect.near(vector.dot(up, vector.pack(sample:mul(0, 1, 0, 0))), 1, 1e-6, 'up points to the crown')
  sample:translate(1, 0, 0)
  expect.near(vector.magnitude(vector.pack(frame:mul(0, 1.6, -1, 1)) - expected), 0, 1e-5, 'the frame is a copy')
end)

return test
