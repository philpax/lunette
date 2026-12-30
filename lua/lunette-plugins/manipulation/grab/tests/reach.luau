-- Covers which interactor pose a grab follows: the direct pose within reach, which the precision modifier alone slows,
-- and the effective pose of the gain pipeline beyond reach, chosen once at the start.
local testing = require '@testing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local function at(x: number): Mat4
  return lovr.math.newMat4():translate(x, 0, 0)
end

-- A surface whose hit lies `distance` metres along the ray, at depth `z`.
local function placed(f: fixture.Fixture, name: string, z: number, distance: number): fixture.Surface
  local surface = f:surface(name, z)
  function surface:raycast(origin: vector): (number?, number?, number?)
    if math.abs(origin.x) <= 0.5 and math.abs(origin.y) <= 0.5 then
      return origin.x + 0.5, 0.5 - origin.y, distance
    end
    return nil, nil, nil
  end
  return surface
end

test('a grab within reach follows the direct pose, and a grab beyond reach the effective pose', function()
  local f = fixture()
  local pointer = f:pointer()
  local near = placed(f, 'near', -0.3, 0.3)
  f:update(pointer, { near }, { grip = true, pose = at(0), directPose = at(0) })
  f:update(pointer, { near }, { grip = true, pose = at(0.05), directPose = at(0.2) })
  expect.near((near.pose:getPosition()), 0.2, 1e-5, 'a target within reach follows the direct pose')
  f:update(pointer, { near }, {})

  local far = placed(f, 'far', -2, 2)
  f:update(pointer, { far }, { grip = true, pose = at(0), directPose = at(0) })
  f:update(pointer, { far }, { grip = true, pose = at(0.05), directPose = at(0.2) })
  expect.near((far.pose:getPosition()), 0.05, 1e-5, 'a target beyond reach follows the effective pose')
  f:update(pointer, { far }, {})
  f:close()
end)

test('reach is decided at the start, and an input without a direct pose is followed by its pose', function()
  local f = fixture()
  local pointer = f:pointer()
  local near = placed(f, 'near', -0.3, 0.3)
  f:update(pointer, { near }, { grip = true, pose = at(0) })
  f:update(pointer, { near }, { grip = true, pose = at(0.1) })
  expect.near((near.pose:getPosition()), 0.1, 1e-5, 'without a direct pose the pose is followed')
  -- The target is carried beyond the threshold, and the grab keeps following the direct pose.
  f:update(
    pointer,
    { near },
    { grip = true, pose = at(0.1):translate(0, 0, 1), directPose = at(0.3):translate(0, 0, 1) }
  )
  expect.near((near.pose:getPosition()), 0.3, 1e-5, 'the grab keeps the reach it started with')
  f:update(pointer, { near }, {})
  f:close()
end)

return test
