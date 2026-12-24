-- Covers the recovery panel in a workspace frame: it opens ahead of the head, is posed in the frame like every
-- surface, is hit and drawn where the frame carries it, and is in view of a user whose frame reclines with them.
local testing = require '@testing'
local config = require '../config'
local panels = require '../private/panel'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local FRAME = lovr.math.newMat4():translate(2, 0, 0):rotate(math.pi / 2, 0, 1, 0)

test('the panel opens ahead of the head, and its frame-relative pose is hit and drawn through the frame', function()
  local native = testing.native()
  local head = lovr.math.newMat4():translate(0.5, 1.6, 0.3):rotate(0.7, 0, 1, 0)
  native.events.headPose:set(head)
  local settings = config.schema.parse {}
  local panel = panels.new(settings, {
    activate = function() end,
    live = function(): boolean
      return true
    end,
    workspaceFrame = function(): Mat4
      return lovr.math.mat4(FRAME)
    end,
  })
  panel:show { reason = 'a test', errors = {}, actions = {} }
  local runtime = lovr.math.newMat4(FRAME):mul(panel.surface.pose)
  local wanted = { panels.placement(head, settings.distance, settings.drop):unpack(true) }
  for index, value in { runtime:unpack(true) } do
    expect.near(value, wanted[index], 1e-5, `the panel opens ahead of the head, component {index}`)
  end

  local ox, oy, oz = runtime:mul(0, 0, 1, 1)
  local dx, dy, dz = runtime:mul(0, 0, -1, 0)
  local x, y, distance = panel.surface:raycast(vector.pack(ox, oy, oz), vector.pack(dx, dy, dz))
  assert(x and y and distance, 'a runtime ray at the panel hits it')
  expect.near(distance, 1, 1e-5, 'at its runtime distance')

  table.clear(native.events.draw)
  panel:draw(native.events.pass)
  local background = nil :: typeof(native.events.draw[1])?
  for _, call in native.events.draw do
    if call[1] == 'plane' then
      background = background or call
    end
  end
  assert(background, 'the panel draws its background')
  local px, py, pz = background.transform:getPosition()
  local rx, ry, rz = runtime:getPosition()
  expect.near(vector.magnitude(vector.pack(px - rx, py - ry, pz - rz)), 0, 1e-5, 'it draws where the frame carries it')
  panel:dispose()
end)

test('a reclined user sees the panel ahead, upright to the head', function()
  -- The user lies on their back and has recentered with the lying-down setting, so the frame reclines with the head.
  local reclined = lovr.math.newMat4():translate(0, 0.4, 0):rotate(math.pi / 2, 1, 0, 0)
  fixture.run(nil, function(env: fixture.Environment): ()
    env.native.events.headPose:set(reclined)
    env.composition:disable 'ui-host'
    env:step()
    local panel = assert(env:panel(), 'the panel shows without the toolkit')
    env:draw()
    local background: Mat4? = nil
    for _, call in env.native.events.draw do
      if call[1] == 'plane' and background == nil then
        background = call.transform
      end
    end
    local seen = lovr.math.newMat4(reclined):invert():mul(assert(background, 'the panel draws'))
    local x, y, z = seen:getPosition()
    expect.near(x, 0, 1e-4, 'the panel is centred in the view')
    expect.truthy(z < -0.5 and math.abs(y / z) < 0.4, 'and ahead of the head, a little below the gaze')
    local _, up = seen:mul(0, 1, 0, 0)
    expect.near(up, 1, 1e-4, 'and upright to the user')
    expect.falsy(panel.dead)
  end, false, lovr.math.newMat4(reclined):translate(0, -1.5, 0))
end)

return test
