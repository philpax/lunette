-- Covers what a follower converts with: every conversion follows a recenter, and each pair undoes the other.
local testing = require '@testing'
local menu = require '@lunette-contracts/menu'
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local follower = require '@lunette-plugins/session/workspace-frame-follower'
local expect = testing.expect
local test = testing.suite()

test('the conversions follow a recenter, and undo each other', function()
  local native = testing.native()
  lovr.headset.getRecenterStatus = function(): string
    return 'unsupported'
  end
  local session = testing.boot(
    { 'frame', 'menu', { id = 'workspace-frame', definition = require('../').definition } },
    { native = native }
  )
  local followed: follower.Follower
  session:use(plugin.consumer<<{}, {}>>({
    name = 'testing/follower',
    requires = { frame.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      followed = follower.follow(context, 'testing/follower/frame')
    end,
  }).definition)
  local point, direction = vector.create(0.3, 1.2, -2), vector.create(0.6, 0, -0.8)
  local function near(actual: vector, wanted: vector, what: string): ()
    expect.near(vector.magnitude(actual - wanted), 0, 1e-5, what)
  end
  local function check(): vector
    local current = followed:current()
    local x, y, z = current:mul(point.x, point.y, point.z)
    near(followed:pointToRuntime(point), vector.create(x, y, z), 'a point in runtime space')
    near(followed:pointToFrame(followed:pointToRuntime(point)), point, 'and back')
    local dx, dy, dz = current:mul(direction.x, direction.y, direction.z, 0)
    near(followed:directionToFrame(vector.create(dx, dy, dz)), direction, 'a direction')
    local pose = lovr.math.newMat4():translate(1, 2, 3):rotate(0.7, 0, 1, 0)
    local back = followed:toFrame(followed:toRuntime(pose))
    near(vector.pack(back:getPosition()), vector.pack(pose:getPosition()), 'a pose')
    return followed:pointToRuntime(point)
  end
  local before = check()
  native.events.headPose:set(lovr.math.newMat4():translate(-3, 1.6, 2):rotate(1.1, 0, 1, 0))
  local result = assert(session:observe(menu.capability).service):invoke 'workspace-frame/recenter'
  expect.equal(result.kind, 'invoked', 'the recenter runs')
  session:update(0.016)
  session:update(0.016)
  expect.truthy(followed:connected(), 'the provider is followed')
  expect.truthy(vector.magnitude(check() - before) > 0.5, 'the recenter moves the frame')
  session:close()
end)

return test
