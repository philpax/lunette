-- Covers the facing and constraint geometry: the orientation that faces a head with the up's roll, the roll kept
-- within the cone around the up and down axes, the offset round trip, turns about an axis, and the axis, plane, and
-- rotation-axis projections.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local expect = testing.expect
local test = testing.suite()

local function axis(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = pose:mul(x, y, z, 0)
  return vector.pack(dx, dy, dz)
end

local function near(actual: vector, wanted: vector, context: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, 1e-5, context)
end

local UP = vector.pack(0, 1, 0)

test('the orientation faces the head with its up towards the given up, in any up', function()
  local position, head = vector.pack(1, 0.5, -2), vector.pack(0, 1.5, 0)
  local turned = assert(facing.toward(position, head, UP, lovr.math.newMat4()))
  near(axis(turned, 0, 0, 1), vector.normalize(head - position), 'the front faces the head')
  expect.near(vector.dot(axis(turned, 1, 0, 0), UP), 0, 1e-6, 'the right axis is level, so roll follows the up')
  expect.truthy(vector.dot(axis(turned, 0, 1, 0), UP) > 0, 'the up axis points up')
  -- A reclined up, such as a lying-down frame's, is just another unit vector.
  local reclined = vector.normalize(vector.pack(0, 1, 1))
  local lying = assert(facing.toward(position, head, reclined, lovr.math.newMat4()))
  near(axis(lying, 0, 0, 1), vector.normalize(head - position), 'the front still faces the head')
  expect.near(vector.dot(axis(lying, 1, 0, 0), reclined), 0, 1e-6, 'roll follows the reclined up')
end)

test(
  'within the cone around the up or down axis roll keeps its last value, and a target at the head has none',
  function()
    local head = vector.pack(0, 0, 0)
    local last = lovr.math.newMat4():rotate(0.7, 0, 1, 0)
    local above = assert(facing.toward(vector.pack(0.01, 2, 0), head, UP, last))
    near(axis(above, 0, 0, 1), vector.normalize(head - vector.pack(0.01, 2, 0)), 'the front faces the head')
    local lastRight = axis(last, 1, 0, 0)
    expect.near(vector.dot(axis(above, 1, 0, 0), lastRight), 1, 1e-3, 'the right axis keeps its last direction')
    local below = assert(facing.toward(vector.pack(0, -2, 0.01), head, UP, last))
    expect.near(vector.dot(axis(below, 1, 0, 0), lastRight), 1, 1e-3, 'below the head as well')
    -- The last orientation's up can be the front itself, as for a panel lying flat overhead.
    local flat = lovr.math.newMat4():rotate(math.pi / 2, 1, 0, 0)
    local overhead = assert(facing.toward(vector.pack(0, 2, 0), head, UP, flat))
    near(axis(overhead, 0, 0, 1), vector.pack(0, -1, 0), 'a panel overhead faces down at the head')
    expect.near(vector.dot(axis(overhead, 1, 0, 0), vector.pack(1, 0, 0)), 1, 1e-5, 'and keeps its right')
    expect.equal(facing.toward(head, head, UP, last), nil, 'a target at the head has no direction to face')
  end
)

test('an offset from a facing orientation gives the orientation back, and placing keeps position and scale', function()
  local orientation = lovr.math.newMat4():rotate(0.4, 1, 0, 0):rotate(0.3, 0, 1, 0)
  local turned = assert(facing.toward(vector.pack(0, 0, -2), vector.zero, UP, lovr.math.newMat4()))
  local offset = facing.offset(turned, orientation)
  local again = lovr.math.newMat4(turned):mul(offset)
  for index, value in { again:unpack(true) } do
    expect.near(value, ({ orientation:unpack(true) })[index], 1e-5, `element {index} of the orientation`)
  end
  local pose = facing.place(vector.pack(1, 2, 3), orientation, vector.pack(2, 2, 2))
  near(facing.position(pose), vector.pack(1, 2, 3), 'the position')
  near(facing.scale(pose), vector.pack(2, 2, 2), 'the scale')
end)

test('a turn keeps the position, and the projections restrict a proposal to an axis, a plane, or a twist', function()
  local start = lovr.math.newMat4():translate(1, 0, -2):rotate(0.2, 0, 0, 1)
  local turned = facing.turn(start, UP, math.pi / 2)
  near(facing.position(turned), vector.pack(1, 0, -2), 'a turn keeps the position')
  near(axis(turned, 0, 0, 1), vector.pack(1, 0, 0), 'and turns the front about the axis')
  local proposed = lovr.math.newMat4():translate(2, 3, -1):rotate(0.5, 0, 1, 0):rotate(0.3, 1, 0, 0)
  local along = facing.onAxis(start, proposed, vector.pack(1, 0, 0))
  near(facing.position(along), vector.pack(2, 0, -2), 'the axis keeps only motion along it')
  near(axis(along, 0, 1, 0), axis(start, 0, 1, 0), 'and the start orientation')
  local across = facing.onPlane(start, proposed, UP)
  near(facing.position(across), vector.pack(2, 0, -1), 'the plane removes motion along its normal')
  local twisted = facing.aboutAxis(start, proposed, UP)
  near(facing.position(twisted), vector.pack(1, 0, -2), 'a twist keeps the position')
  local yawOnly =
    facing.aboutAxis(lovr.math.newMat4(), lovr.math.newMat4():rotate(0.5, 0, 1, 0):rotate(0.3, 1, 0, 0), UP)
  expect.near(vector.dot(axis(yawOnly, 0, 1, 0), UP), 1, 1e-5, 'the twist about up leaves the up axis upright')
  expect.truthy(vector.dot(axis(yawOnly, 0, 0, 1), vector.pack(1, 0, 0)) > 0.3, 'and keeps the yaw')
end)

test('yaw, pitch, and roll compose back to the orientation, and a twist measures the turn about one axis', function()
  for _, angles in { { 0.4, -0.3, 0.2 }, { -2.5, 1.2, -0.7 }, { 1, 0, 0 } } do
    local orientation = facing.fromAngles(angles[1], angles[2], angles[3])
    local yaw, pitch, roll = facing.angles(orientation)
    expect.near(yaw, angles[1], 1e-5, 'the yaw')
    expect.near(pitch, angles[2], 1e-5, 'the pitch')
    expect.near(roll, angles[3], 1e-5, 'the roll')
  end
  local _, upright, level = facing.angles(lovr.math.newMat4():rotate(0.8, 0, 1, 0))
  expect.near(upright, 0, 1e-6, 'a turn about the up keeps the pitch level')
  expect.near(level, 0, 1e-6, 'and the roll')
  local front = axis(facing.fromAngles(0, 0.3, 0), 0, 0, 1)
  expect.truthy(front.y < 0, 'a positive pitch tilts the front down')
  local _, flat = facing.angles(facing.fromAngles(0.3, math.pi / 2, 0))
  expect.near(flat, math.pi / 2, 1e-6, 'a panel lying flat reads a quarter turn of pitch')
  local start = lovr.math.newMat4():rotate(0.3, 1, 0, 0)
  local turned = lovr.math.newMat4():rotate(0.7, 0, 1, 0):mul(start)
  expect.near(facing.twist(start, turned, UP), 0.7, 1e-5, 'a twist reads the turn about the axis')
  expect.near(facing.twist(start, turned, vector.pack(1, 0, 0)), 0, 1e-5, 'and none about another axis')
end)

test('an orientation turned onto the up or down axis in single-precision steps reads its whole turn as yaw', function()
  for _, side in { 1, -1 } do
    local turned = facing.fromAngles(3, side * (math.pi / 2 - 0.3), 0)
    local right = vector.normalize(axis(turned, 1, 0, 0))
    for _ = 1, 100 do
      turned = facing.turn(turned, right, side * 0.003)
    end
    -- Whether a front reads as the axis itself or as a rounding error off it depends on its length, so the case takes
    -- the pose at many scales.
    local strayed = 0
    for step = 0, 100 do
      local scaled = lovr.math.newMat4(turned):scale(1 + step / 100)
      if math.abs(vector.normalize(axis(scaled, 0, 0, 1)).y) < 1 then
        strayed += 1
      end
      local yaw, pitch, roll = facing.angles(scaled)
      expect.near(yaw, 3, 1e-3, 'the turn is all yaw')
      expect.near(pitch, side * math.pi / 2, 1e-3, 'the pitch is a quarter turn')
      expect.equal(roll, 0, 'and there is no roll')
      local again = facing.fromAngles(yaw, pitch, roll)
      for _, unit in { vector.create(1, 0, 0), vector.create(0, 1, 0), vector.create(0, 0, 1) } do
        local x, y, z = vector.unpack(unit)
        expect.near(vector.magnitude(axis(again, x, y, z) - axis(turned, x, y, z)), 0, 2e-3, 'the angles compose back')
      end
    end
    expect.truthy(strayed > 0, 'some scales leave the front a rounding error off the axis')
  end
end)

test('a move within a subspace meets an offset along a normal, and removing the normal keeps the rest', function()
  local plane = { vector.pack(1, 0, 0), vector.pack(0, 1, 0) }
  local slanted = vector.normalize(vector.pack(1, 0, 1))
  local move = assert(facing.within(plane, slanted, 0.1), 'the plane reaches along the slanted normal')
  expect.near(vector.dot(move, slanted), 0.1, 1e-6, 'the move meets the offset')
  expect.near(move.z, 0, 1e-6, 'within the plane')
  expect.equal(facing.within(plane, vector.pack(0, 0, 1), 0.1), nil, 'the plane does not reach along its normal')
  local rest = facing.without(plane, slanted)
  expect.equal(#rest, 1, 'one direction remains')
  expect.near(math.abs(rest[1].y), 1, 1e-6, 'the one the normal does not move along')
  expect.equal(#facing.without(plane, vector.pack(0, 0, 1)), 2, 'a normal the plane does not reach removes nothing')
end)

return test
