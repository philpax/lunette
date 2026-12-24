-- Covers where the keyboard opens: in front of the head, level with the workspace frame, whatever the frame is.
local testing = require '@testing'
local place = require '../private/placement'
local config = require '../config'
local expect = testing.expect
local test = testing.suite()

-- The pose the keyboard opens at for a head pose in a frame.
local function opened(frame: Mat4, head: Mat4): Mat4
  local native = testing.native()
  native.events.headPose:set(lovr.math.newMat4(frame):mul(head))
  local pose = lovr.math.newMat4()
  local target = {
    setPose = function(_self: any, given: Mat4): ()
      pose:set(given)
    end,
  }
  place(target :: any, config.schema.parse({}).placement, frame)
  return pose
end

test('the keyboard opens at the same pose in any workspace frame for the same head pose in it', function()
  local head = lovr.math.newMat4():translate(0.3, 1.6, -0.2):rotate(0.4, 0, 1, 0):rotate(-0.3, 1, 0, 0)
  local default = { opened(lovr.math.newMat4(), head):unpack(true) }
  local turned = lovr.math.newMat4():translate(2, 0.5, -1):rotate(math.pi / 2, 0, 1, 0):rotate(1.2, 1, 0, 0)
  for index, value in { opened(turned, head):unpack(true) } do
    expect.near(value, default[index], 1e-5, `component {index} of the frame-relative pose`)
  end
end)

return test
