-- Covers the controller's grab modifiers and axes: the trigger held during a grip grab makes the panel follow the full
-- pose and its release returns to facing with the offset of that moment, the depth axis moves the panel at a speed
-- proportional to its depth within the reach limits, and the yaw axis turns it about the workspace frame's up.
local testing = require '@testing'
local facing = require '@lunette-plugins/manipulation/facing'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local UP = vector.pack(0, 1, 0)

local function axis(pose: Mat4, x: number, y: number, z: number): vector
  local dx, dy, dz = pose:mul(x, y, z, 0)
  return vector.normalize(vector.pack(dx, dy, dz))
end

local function same(actual: Mat4, wanted: Mat4, context: string): ()
  local expected = { wanted:unpack(true) }
  for index, value in { actual:unpack(true) } do
    expect.near(value, expected[index], 1e-4, `element {index} of {context}`)
  end
end

test('the trigger during a grip grab follows the full pose, and its release returns to facing', function()
  local f = fixture()
  local pointer = f:pointer()
  local plate = f:surface 'plate'
  local initial = lovr.math.newMat4(plate.pose)
  f:update(pointer, { plate }, { grip = true })
  local twisted = lovr.math.newMat4():translate(0.2, 0, 0):rotate(0.7, 0, 0, 1)
  f:update(pointer, { plate }, { grip = true, buttons = { left = true }, pose = twisted })
  same(plate.pose, lovr.math.newMat4(twisted):mul(initial), 'the rigidly held pose')
  local offset = facing.offset(
    assert(facing.toward(facing.position(plate.pose), vector.zero, UP, lovr.math.newMat4())),
    facing.orientation(plate.pose)
  )
  f:update(pointer, { plate }, { grip = true, pose = twisted })
  f:update(pointer, { plate }, { grip = true, pose = lovr.math.newMat4():translate(-0.3, 0, 0):rotate(0.7, 0, 0, 1) })
  local toward = assert(facing.toward(facing.position(plate.pose), vector.zero, UP, lovr.math.newMat4()))
  same(facing.offset(toward, facing.orientation(plate.pose)), offset, 'the offset kept from the release')
  f:close()
end)

test('the depth axis moves the panel at a speed proportional to its depth, within the reach limits', function()
  local f = fixture()
  local pointer = f:pointer()
  local near, far = f:surface('near', -2), f:surface('far', -4)
  f:update(pointer, { near }, { grip = true })
  f:update(pointer, { near }, { grip = true, scrollY = 1, dt = 0.1 })
  local _, _, z = near.pose:getPosition()
  expect.near(z, -2 * math.exp(0.12), 1e-4, 'a full deflection grows the depth by the reach scale per second')
  f:update(pointer, { near }, { grip = true, scrollY = 0.1, dt = 1 })
  local _, _, still = near.pose:getPosition()
  expect.near(still, z, 1e-6, 'a deflection within the dead zone moves nothing')
  f:update(pointer, { near }, { grip = true, scrollY = 1, dt = 10 })
  _, _, z = near.pose:getPosition()
  expect.near(z, -6, 1e-4, 'the reach maximum stops the push')
  f:update(pointer, { near }, {})
  local other = f:pointer()
  f:update(other, { far }, { grip = true })
  f:update(other, { far }, { grip = true, scrollY = 1, dt = 0.1 })
  local _, _, farZ = far.pose:getPosition()
  expect.near(-4 - farZ, 2 * (2 * math.exp(0.12) - 2), 1e-4, 'twice as far moves twice as fast')
  f:update(other, { far }, {})
  f:close()
end)

test("the yaw axis turns the panel about the workspace frame's up", function()
  local frame = lovr.math.newMat4():rotate(0.5, 1, 0, 0)
  local f = fixture { frame = frame }
  f:head(frame)
  local pointer = f:pointer()
  local plate = f:surface 'plate'
  f:update(pointer, { plate }, { grip = true, pose = frame })
  f:update(pointer, { plate }, { grip = true, pose = frame, scrollX = 1, dt = 0.1 })
  -- The thumbstick turned right turns the panel clockwise seen from above, by the yaw speed over the step.
  local expected = lovr.math.newMat4():rotate(-0.2, 0, 1, 0)
  same(facing.orientation(plate.pose), expected, 'the turned orientation in the frame')
  expect.near(vector.dot(axis(plate.pose, 0, 1, 0), UP), 1, 1e-5, 'the up axis stays the frame up')
  f:update(pointer, { plate }, { grip = true, pose = lovr.math.newMat4(frame):translate(0.2, 0, 0) })
  local toward = assert(facing.toward(facing.position(plate.pose), vector.zero, UP, lovr.math.newMat4()))
  same(facing.offset(toward, facing.orientation(plate.pose)), expected, 'the turn stays as the facing offset')
  f:close()
end)

test(
  'a change of mode rebases on what the grab proposed, so an assist that snapped the panel does not hold it',
  function()
    local f = fixture()
    -- An assist that snaps the panel's x to zero within a tenth of a metre, as alignment snapping does to an edge.
    f.service:addStage(f.owner, {
      kind = 'assist',
      run = function(_session: any, state: any): any
        local pose = state.pose
        if not pose then
          return state
        end
        local x = pose:getPosition()
        if math.abs(x) >= 0.1 then
          return state
        end
        local snapped = table.clone(state)
        snapped.pose = lovr.math.newMat4():translate(-x, 0, 0):mul(pose)
        return snapped
      end,
    })
    local pointer = f:pointer()
    local plate = f:surface 'plate'
    f:update(pointer, { plate }, { grip = true })
    f:update(pointer, { plate }, { grip = true, pose = lovr.math.newMat4():translate(0.06, 0, 0) })
    expect.near((plate.pose:getPosition()), 0, 1e-6, 'the assist snaps the carried panel')
    f:update(
      pointer,
      { plate },
      { grip = true, buttons = { left = true }, pose = lovr.math.newMat4():translate(0.06, 0, 0) }
    )
    f:update(
      pointer,
      { plate },
      { grip = true, buttons = { left = true }, pose = lovr.math.newMat4():translate(0.12, 0, 0) }
    )
    expect.near((plate.pose:getPosition()), 0.12, 1e-5, 'rigid follow continues from the proposal, past the snap')
    f:update(pointer, { plate }, {})
    f:close()
  end
)

return test
