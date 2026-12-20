local testing = require '@testing'
local fixture = require './support/source-controls'
local expect = testing.expect
local test = testing.suite()

test('the attention badge draws beside its panel where the workspace frame carries it', function()
  local frame = lovr.math.newMat4():translate(2, 0, 0):rotate(math.pi / 2, 0, 1, 0)
  local env = fixture.boot { settings = { sourceMode = 'attention' }, workspaceFrame = frame }
  local panel = fixture.window(env, 31, env.native.newProcess(31))
  -- The head looks along the frame's forward from the frame's origin at eye height, at the panel two metres ahead.
  env.running:pose('head', lovr.math.newMat4(frame):translate(0, 1.5, 0))
  env.running:tracked('left', false)
  env.running:step(0.4)
  table.clear(env.native.events.draw)
  env.running:draw()
  local corner =
    lovr.math.newMat4(frame):mul(panel.pose):translate(panel.width / 2 + 0.08, panel.height / 2 + 0.06, 0.01)
  local cx, cy, cz = corner:getPosition()
  local found = false
  for _, call in env.native.events.draw do
    if call[1] == 'plane' then
      local x, y, z = lovr.math.mat4(call.transform):mul(call[2] :: Mat4):getPosition()
      found = found or vector.magnitude(vector.pack(x - cx, y - cy, z - cz)) < 1e-4
    end
  end
  expect.truthy(found, 'the badge draws at the corner of the panel in runtime space')
  env.running:close()
end)

return test
