-- Covers the frames a recenter computes from one head sample, with and without the lying-down setting and a runtime
-- recenter.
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

local function forward(frame: Mat4): vector
  local x, y, z = frame:mul(0, 0, -1, 0)
  return vector.pack(x, y, z)
end

test('the gravity frame takes the head yaw and horizontal position and keeps the floor', function()
  for _, yaw in { 0, 0.7, -2.5 } do
    local frame = recenter.gravity(head(1.2, 1.65, -0.4, yaw, 0.5, 0.3))
    local x, y, z = frame:getPosition()
    expect.near(x, 1.2, 1e-5, 'the head across')
    expect.near(y, 0, 1e-6, 'the floor height')
    expect.near(z, -0.4, 1e-5, 'the head along')
    local up = vector.pack(frame:mul(0, 1, 0, 0))
    expect.near(up.y, 1, 1e-6, 'up stays gravity up despite pitch and roll')
    same(frame, lovr.math.newMat4():translate(1.2, 0, -0.4):rotate(yaw, 0, 1, 0), `the frame at yaw {yaw}`)
  end
end)

test('a head looking straight down or up still gives the heading its view would level out to', function()
  local down = forward(recenter.gravity(head(0, 1.6, 0, 0.4, -math.pi / 2)))
  local up = forward(recenter.gravity(head(0, 1.6, 0, 0.4, math.pi / 2)))
  for _, direction in { down, up } do
    expect.near(direction.x, -math.sin(0.4), 1e-5, 'the heading across')
    expect.near(direction.z, -math.cos(0.4), 1e-5, 'the heading along')
  end
end)

test('the lying-down frame takes the head pose, so up points to the crown and the origin is the head', function()
  local sample = head(0.3, 0.6, 0.2, 1.1, 1.4, 0.2)
  local frame = recenter.frame(sample, true)
  same(frame, sample, 'the frame is the head pose')
  sample:translate(1, 0, 0)
  expect.near((frame:getPosition()), 0.3, 1e-6, 'the frame is a copy')
  same(recenter.frame(sample, false), recenter.gravity(sample), 'without the setting the frame is gravity aligned')
end)

test(
  'after a runtime recenter the gravity frame is the default and the lying-down frame keeps only pitch and roll',
  function()
    local sample = head(0.8, 0.5, -1.5, 2.2, 1.3, -0.4)
    same(recenter.relative(sample, false), lovr.math.newMat4(), 'the new origin is the gravity frame')
    same(recenter.relative(sample, true), head(0, 0.5, 0, 0, 1.3, -0.4), 'the head relative to the new origin')
  end
)

return test
