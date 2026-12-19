-- Covers the upright example as a registered constraint stage on a running interaction service.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local upright = require '../upright'
local expect = testing.expect
local test = testing.suite()

test('the stage keeps every proposal level, exact ones included, until the plugin ends', function()
  testing.native()
  local session = testing.start { 'drops', 'focus', 'interaction', { id = 'upright', definition = upright.definition } }
  local observed = session:observe(interaction.capability)
  local service, owner = assert(observed.service), assert(observed.context)
  local surface = {
    dead = false,
    pose = lovr.math.newMat4():translate(0, 1, -2),
    raycast = function(): (number?, number?, number?)
      return nil, nil, nil
    end,
    setPose = function(self: { pose: Mat4 }, pose: Mat4)
      self.pose:set(pose)
    end,
  }
  local control = assert(service:begin(owner, { target = assert(service:targetFor(surface :: any)) }))
  local tilted = lovr.math.newMat4():translate(1, 2, -3):rotate(0.6, 0, 1, 0):rotate(0.4, 1, 0, 0):rotate(0.3, 0, 0, 1)
  for _, kind in { 'motion', 'exact' } :: { interaction.ProposalKind } do
    control:propose({ pose = tilted }, kind)
    local x, y, z = surface.pose:getPosition()
    expect.near(x, 1, 1e-5, 'the position is kept')
    expect.near(y, 2, 1e-5, 'the height is kept')
    expect.near(z, -3, 1e-5, 'the depth is kept')
    local _, upY = surface.pose:mul(0, 1, 0, 0)
    expect.near(upY, 1, 1e-5, 'the panel stays upright for a ' .. kind .. ' proposal')
    local forwardX, forwardY, forwardZ = surface.pose:mul(0, 0, -1, 0)
    local tiltedX, _, tiltedZ = tilted:mul(0, 0, -1, 0)
    expect.near(forwardY, 0, 1e-5, 'the forward direction is level')
    expect.near(math.atan2(-forwardX, -forwardZ), math.atan2(-tiltedX, -tiltedZ), 1e-5, 'the yaw is kept')
  end
  assert(session.instances.upright):disable()
  control:propose { pose = tilted }
  local _, upY = surface.pose:mul(0, 1, 0, 0)
  expect.truthy(upY < 0.99, 'the stage ends with its plugin')
  control:commit()
  session:close()
end)

return test
