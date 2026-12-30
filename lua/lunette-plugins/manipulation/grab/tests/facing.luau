-- Covers the facing policy of a grab: the held panel faces the head's position and keeps its orientation offset, the
-- head's orientation does not turn it, roll follows the workspace frame's up in a reclined and in a rotated frame,
-- roll holds within the cone around the up axis, and a panel at the head keeps its orientation.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local UP = vector.pack(0, 1, 0)

local function axis(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = pose:mul(x, y, z, 0)
  return vector.normalize(vector.pack(dx, dy, dz))
end

local function near(actual: vector, wanted: vector, context: string): ()
  expect.near(vector.magnitude(actual - wanted), 0, 1e-4, context)
end

-- The head's position in a frame, for a head at `head` in runtime space.
local function inFrame(frame: Mat4, head: vector): vector
  return lovr.math.newMat4(frame):invert():mul(head)
end

-- Grabs the surface with a grip at the frame's origin, where the head is, then moves the hand to `moved` in the frame.
-- The scene is therefore the same in every frame, turned with it.
local function grabAndMove(
  frame: Mat4?,
  tilt: Mat4?,
  moved: Mat4
): (fixture.Fixture, fixture.Surface, interaction.Pointer)
  local f = fixture { frame = frame }
  local origin = frame or lovr.math.newMat4()
  f:head(origin)
  local pointer = f:pointer()
  local plate = f:surface 'plate'
  if tilt then
    plate.pose:set(lovr.math.newMat4():translate(0, 0, -2):mul(tilt))
  end
  f:update(pointer, { plate }, { grip = true, pose = origin })
  assert(pointer.session, 'the grip grabs')
  f:update(pointer, { plate }, { grip = true, pose = lovr.math.newMat4(origin):mul(moved) })
  return f, plate, pointer
end

test('the held panel faces the head and keeps its orientation offset', function()
  local tilt = lovr.math.newMat4():rotate(-0.3, 1, 0, 0)
  local f, plate = grabAndMove(nil, tilt, lovr.math.newMat4():rotate(0.6, 0, 1, 0))
  local position = facing.position(plate.pose)
  near(position, vector.pack(-2 * math.sin(0.6), 0, -2 * math.cos(0.6)), 'the position swings with the hand')
  local toward = assert(facing.toward(position, vector.zero, UP, lovr.math.newMat4()))
  local offset = facing.offset(toward, facing.orientation(plate.pose))
  for index, value in { offset:unpack(true) } do
    expect.near(value, ({ tilt:unpack(true) })[index], 1e-4, `element {index} of the kept offset`)
  end
  f:close()
end)

test("the head's orientation does not turn the held panel", function()
  local turned = lovr.math.newMat4():translate(0.5, 0, 0)
  local f, plate, pointer = grabAndMove(nil, nil, turned)
  local first = lovr.math.newMat4(plate.pose)
  f:head(lovr.math.newMat4():rotate(1, 0, 1, 0):rotate(0.4, 1, 0, 0))
  f:update(pointer, { plate }, { grip = true, pose = turned })
  for index, value in { plate.pose:unpack(true) } do
    expect.near(value, ({ first:unpack(true) })[index], 1e-5, `element {index} after the head turned in place`)
  end
  near(axis(plate.pose, 0, 0, 1), vector.normalize(-facing.position(plate.pose)), 'the panel still faces the head')
  f:close()
end)

test("roll follows a reclined workspace frame's up, not gravity", function()
  -- A lying-down frame: its up points along runtime -Z, and its forward along runtime -Y.
  local frame = lovr.math.newMat4():rotate(math.pi / 2, 1, 0, 0)
  local f, plate = grabAndMove(frame, nil, lovr.math.newMat4():rotate(0.5, 0, 1, 0):rotate(0.3, 1, 0, 0))
  local head = inFrame(frame, facing.position(frame))
  local position = facing.position(plate.pose)
  near(axis(plate.pose, 0, 0, 1), vector.normalize(head - position), 'the panel faces the head')
  expect.near(vector.dot(axis(plate.pose, 1, 0, 0), UP), 0, 1e-4, 'its right axis is level in the frame')
  local runtime = lovr.math.newMat4(frame):mul(plate.pose)
  local gravity = vector.pack(0, 1, 0)
  expect.truthy(
    math.abs(vector.dot(axis(runtime, 1, 0, 0), gravity)) > 0.05,
    'and not level against gravity, which the frame does not follow'
  )
  f:close()
end)

test("roll follows a turned and offset workspace frame's up", function()
  local frame = lovr.math.newMat4():translate(2, 0, 0):rotate(math.pi / 2, 0, 1, 0):rotate(0.4, 1, 0, 0)
  local f, plate = grabAndMove(frame, nil, lovr.math.newMat4():translate(0.3, 0.2, 0):rotate(0.4, 0, 1, 0))
  local head = inFrame(frame, facing.position(frame))
  local position = facing.position(plate.pose)
  near(axis(plate.pose, 0, 0, 1), vector.normalize(head - position), 'the panel faces the head')
  expect.near(vector.dot(axis(plate.pose, 1, 0, 0), UP), 0, 1e-4, 'its right axis is level in the frame')
  f:close()
end)

test(
  'overhead, roll keeps its last value while the hand turns beneath, and a panel at the head keeps its orientation',
  function()
    local f = fixture()
    local pointer = f:pointer()
    local plate = f:surface 'plate'
    f:update(pointer, { plate }, { grip = true })
    -- The hand points straight up, so the panel lies overhead, within the cone around the up axis.
    for _, angle in { 0.5, 1, 1.4, math.pi / 2 } do
      f:update(pointer, { plate }, { grip = true, pose = lovr.math.newMat4():rotate(angle, 1, 0, 0) })
    end
    near(facing.position(plate.pose), vector.pack(0, 2, 0), 'the panel is overhead')
    near(axis(plate.pose, 0, 0, 1), vector.pack(0, -1, 0), 'facing down at the head')
    local right = axis(plate.pose, 1, 0, 0)
    local upright = lovr.math.newMat4():rotate(0.8, 0, 1, 0):rotate(math.pi / 2, 1, 0, 0)
    f:update(pointer, { plate }, { grip = true, pose = upright })
    near(axis(plate.pose, 1, 0, 0), right, 'turning the hand beneath it keeps its roll')
    -- The head moves to where the panel will be, which leaves it nothing to face.
    local before = facing.orientation(plate.pose)
    local reach = lovr.math.newMat4(upright):translate(0.1, 0, 0)
    f:head(lovr.math.newMat4():translate(reach:mul(vector.pack(0, 0, -2))))
    f:update(pointer, { plate }, { grip = true, pose = reach })
    for index, value in { facing.orientation(plate.pose):unpack(true) } do
      expect.near(value, ({ before:unpack(true) })[index], 1e-5, `element {index} of the kept orientation`)
    end
    f:close()
  end
)

return test
